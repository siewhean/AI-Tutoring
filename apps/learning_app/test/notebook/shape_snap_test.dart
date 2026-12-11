import 'dart:io';
import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/notebook/notebook_controller.dart';
import 'package:learning_app/notebook/notebook_screen.dart';
import 'package:learning_app/notebook/shape_snap.dart';
import 'package:universal_ink/universal_ink.dart';
import 'settle.dart';

/// A hand-drawn-looking path through [corners] with a small wobble.
List<InkPoint> wobbly(List<List<double>> corners, {bool close = false, double wobble = 1.5}) {
  final pts = <InkPoint>[];
  final cs = close ? [...corners, corners.first] : corners;
  var t = 0, k = 0;
  for (var i = 0; i < cs.length - 1; i++) {
    final a = cs[i], b = cs[i + 1];
    for (var s = 0; s < 20; s++) {
      final f = s / 20;
      pts.add(InkPoint(a[0] + (b[0] - a[0]) * f + wobble * math.sin(k * 1.7),
          a[1] + (b[1] - a[1]) * f + wobble * math.cos(k * 1.3), t));
      t += 8;
      k++;
    }
  }
  pts.add(InkPoint(cs.last[0], cs.last[1] + 2, t));
  return pts;
}

List<InkPoint> wobblyCircle(double cx, double cy, double rx, double ry) => [
      for (var i = 0; i <= 60; i++)
        InkPoint(cx + rx * math.cos(i * 2 * math.pi / 58) + math.sin(i * 1.1),
            cy + ry * math.sin(i * 2 * math.pi / 58) + math.cos(i * 0.7), i * 8),
    ];

void main() {
  test('a wobbly straight stroke becomes a line', () {
    final s = ShapeSnap.recognise(wobbly([[100, 100], [300, 140]]))!;
    expect(s.shape, SnapShape.line);
    expect(s.points.first.x, closeTo(100, 3));
    expect(s.points.last.x, closeTo(300, 3));
  });

  test('closed shapes are recognised', () {
    expect(ShapeSnap.recognise(wobbly([[100, 100], [300, 100], [300, 220], [100, 220]], close: true))!.shape,
        SnapShape.rectangle);
    expect(ShapeSnap.recognise(wobbly([[200, 100], [300, 260], [100, 260]], close: true))!.shape, SnapShape.triangle);
    expect(ShapeSnap.recognise(wobblyCircle(200, 200, 80, 80))!.shape, SnapShape.circle);
    expect(ShapeSnap.recognise(wobblyCircle(200, 200, 120, 60))!.shape, SnapShape.ellipse);
  });

  test('a level rectangle snaps square to the page', () {
    final s = ShapeSnap.recognise(wobbly([[100, 100], [300, 104], [298, 220], [102, 218]], close: true))!;
    expect(s.shape, SnapShape.rectangle);
    final ys = s.points.map((p) => p.y).toSet();
    expect(ys.where((y) => (y - s.points.first.y).abs() < 0.01).length, greaterThan(0));
  });

  test('handwriting and small marks stay as drawn', () {
    expect(ShapeSnap.recognise(wobbly([[100, 100], [110, 108]])), isNull); // too small
    // An open zigzag (like a "z" or "w") is neither a line nor closed.
    expect(ShapeSnap.recognise(wobbly([[100, 100], [200, 100], [100, 200], [200, 200]])), isNull);
  });

  test('snapped points draw at an even pen width', () {
    final s = ShapeSnap.recognise(wobblyCircle(200, 200, 80, 80))!;
    expect(s.points.every((p) => p.pressure == 0.5), isTrue);
  });

  group('on the notebook page', () {
    late Directory tmp;
    late NotebookController c;
    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('snap');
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

    Future<List<InkPoint>> drawLoop(WidgetTester tester, Rect area, {required bool hold}) async {
      final o = area.center;
      final g = await tester.createGesture(kind: PointerDeviceKind.stylus, pointer: 30);
      await g.down(o);
      for (final d in const [Offset(150, 3), Offset(152, 100), Offset(-2, 98), Offset(1, 2)]) {
        await g.moveTo(o + d);
      }
      if (hold) await tester.pump(const Duration(milliseconds: 600));
      final before = c.revision;
      await liftAndSettle(tester, g.up, () => c.revision > before, c: c);
      return c.page.strokes.values.last.points;
    }

    testWidgets('draw a box and hold: it snaps to a clean rectangle', (tester) async {
      final area = await open(tester);
      final pts = await drawLoop(tester, area, hold: true);
      expect(pts.every((p) => p.pressure == 0.5), isTrue);
      expect(pts.length, greaterThan(50));
    });

    testWidgets('draw a box and lift without holding: it stays as drawn', (tester) async {
      final area = await open(tester);
      final pts = await drawLoop(tester, area, hold: false);
      expect(pts.length, lessThan(10));
    });
  });
}
