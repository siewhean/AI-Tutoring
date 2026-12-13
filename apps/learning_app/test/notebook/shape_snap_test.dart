import 'dart:io';
import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/notebook/notebook_controller.dart';
import 'package:learning_app/notebook/notebook_screen.dart';
import 'package:learning_app/notebook/page_painters.dart';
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
    final s = ShapeSnap.recognise(wobbly([
      [100, 100],
      [300, 140]
    ]))!;
    expect(s.shape, SnapShape.line);
    expect(s.points.first.x, closeTo(100, 3));
    expect(s.points.last.x, closeTo(300, 3));
  });

  test('closed shapes are recognised', () {
    expect(
        ShapeSnap.recognise(wobbly([
          [100, 100],
          [300, 100],
          [300, 220],
          [100, 220]
        ], close: true))!
            .shape,
        SnapShape.rectangle);
    expect(
        ShapeSnap.recognise(wobbly([
          [200, 100],
          [300, 260],
          [100, 260]
        ], close: true))!
            .shape,
        SnapShape.triangle);
    expect(ShapeSnap.recognise(wobblyCircle(200, 200, 80, 80))!.shape, SnapShape.circle);
    expect(ShapeSnap.recognise(wobblyCircle(200, 200, 120, 60))!.shape, SnapShape.ellipse);
  });

  test('a level rectangle snaps square to the page', () {
    final s = ShapeSnap.recognise(wobbly([
      [100, 100],
      [300, 104],
      [298, 220],
      [102, 218]
    ], close: true))!;
    expect(s.shape, SnapShape.rectangle);
    final ys = s.points.map((p) => p.y).toSet();
    expect(ys.where((y) => (y - s.points.first.y).abs() < 0.01).length, greaterThan(0));
  });

  test('handwriting and small marks stay as drawn', () {
    expect(
        ShapeSnap.recognise(wobbly([
          [100, 100],
          [110, 108]
        ])),
        isNull); // too small
    // An open zigzag (like a "z" or "w") is neither a line nor closed.
    expect(
        ShapeSnap.recognise(wobbly([
          [100, 100],
          [200, 100],
          [100, 200],
          [200, 200]
        ])),
        isNull);
  });

  test('lines snap only to level, upright and 45 degrees', () {
    final level = ShapeSnap.recognise(wobbly([
      [100, 100],
      [300, 106]
    ], wobble: 0.5))!; // about 1.7 degrees
    expect(level.points.last.y, closeTo(level.points.first.y, 0.01));
    final diagonal = ShapeSnap.snapAngle(Offset.zero, Offset(math.cos(0.75), math.sin(0.75)) * 100); // 43 degrees
    expect(math.atan2(diagonal.dy, diagonal.dx), closeTo(math.pi / 4, 1e-9));
    final upright = ShapeSnap.snapAngle(Offset.zero, Offset(math.cos(1.53), math.sin(1.53)) * 100); // 87.7 degrees
    expect(math.atan2(upright.dy, upright.dx), closeTo(math.pi / 2, 1e-9));
    final steep = ShapeSnap.snapAngle(Offset.zero, Offset(math.cos(-2.37), math.sin(-2.37)) * 100); // -135.8 degrees
    expect(math.atan2(steep.dy, steep.dx), closeTo(-3 * math.pi / 4, 1e-9));
    // 30 and 60 degrees are left as drawn: only level, upright and 45 degrees snap.
    for (final a in const [math.pi / 6, math.pi / 3, 0.65]) {
      final kept = ShapeSnap.snapAngle(Offset.zero, Offset(math.cos(a), math.sin(a)) * 100);
      expect(math.atan2(kept.dy, kept.dx), closeTo(a, 1e-9));
    }
  });

  test('a snapped shape follows the Pencil before lifting', () {
    // A box: the corner under the Pencil moves, the opposite corner stays.
    final box = ShapeSnap.recognise(wobbly([
      [100, 100],
      [300, 100],
      [300, 220],
      [100, 220]
    ], close: true))!;
    final grown = box.follow(const Offset(100, 100), const Offset(60, 40));
    final xs = grown.points.map((p) => p.x), ys = grown.points.map((p) => p.y);
    expect(xs.reduce(math.min), closeTo(60, 3));
    expect(ys.reduce(math.min), closeTo(40, 3));
    expect(xs.reduce(math.max), closeTo(300, 3));
    expect(ys.reduce(math.max), closeTo(220, 3));

    // A circle grows from its centre.
    final circle = ShapeSnap.recognise(wobblyCircle(200, 200, 80, 80))!;
    final bigger = circle.follow(const Offset(280, 200), const Offset(320, 200));
    expect(bigger.rx, closeTo(circle.rx * 1.5, 0.5));
    expect(bigger.centre, circle.centre);

    // A triangle turns about its centre.
    final tri = ShapeSnap.recognise(wobbly([
      [200, 100],
      [300, 260],
      [100, 260]
    ], close: true))!;
    final c = tri.corners.reduce((a, b) => a + b) / 3;
    final from = tri.corners.first, to = c + Offset(-(from - c).dy, (from - c).dx); // a quarter turn
    final turned = tri.follow(from, to);
    expect((turned.corners.first - to).distance, lessThan(1));

    // A line's end follows, snapping level.
    final line = ShapeSnap.recognise(wobbly([
      [100, 100],
      [300, 100]
    ], wobble: 0.5))!;
    final longer = line.follow(const Offset(300, 100), const Offset(400, 103));
    expect(longer.points.last.x, closeTo(400, 0.5));
    expect(longer.points.last.y, closeTo(100, 0.5));
  });

  test('a shaft with a barb back at its tip becomes a clean arrow, angle snapped', () {
    final s = ShapeSnap.recognise(wobbly([
      [100, 200],
      [300, 203], // shaft, about 1 degree off level
      [285, 190], // one barb back towards the shaft
    ], wobble: 0.5))!;
    expect(s.shape, SnapShape.arrow);
    expect(s.corners.last.dy, closeTo(s.corners.first.dy, 0.01), reason: 'level');
    // The head: points beyond the shaft line on both sides, back from the tip.
    final tip = s.corners.last;
    final off = s.points.where((p) => (p.y - tip.dy).abs() > 3).toList();
    expect(off.any((p) => p.y < tip.dy) && off.any((p) => p.y > tip.dy), isTrue, reason: 'two wings');
    expect(off.every((p) => p.x < tip.dx), isTrue, reason: 'wings point back');
  });

  test('a held arrow follows the Pencil: its tip moves and the head is redrawn there', () {
    final s = ShapeSnap.recognise(wobbly([
      [100, 200],
      [300, 200],
      [285, 188],
    ], wobble: 0.5))!;
    final moved = s.follow(const Offset(285, 188), const Offset(385, 188));
    expect(moved.shape, SnapShape.arrow);
    expect(moved.corners.last.dx, closeTo(400, 2));
    expect(moved.points.map((p) => p.x).reduce(math.max), closeTo(moved.corners.last.dx, 0.01));
  });

  test('a scribble is not an arrow; a triangle is still a triangle', () {
    expect(
        ShapeSnap.recognise(wobbly([
          [100, 100],
          [300, 100],
          [200, 260],
        ], close: true))!
            .shape,
        SnapShape.triangle);
    final zigzag = ShapeSnap.recognise(wobbly([
      [100, 100],
      [160, 160],
      [220, 100],
      [280, 160],
    ]));
    expect(zigzag?.shape, isNot(SnapShape.arrow));
  });

  test('on ruled paper a level line near a rule sits on it; elsewhere it stays put', () {
    final near = ShapeSnap.recognise(
        wobbly([
          [100, 163],
          [300, 163]
        ], wobble: 0.3),
        ruleSpacing: 32,
        pageHeight: 1024)!;
    expect(near.corners.first.dy, 160);
    expect(near.points.every((p) => (p.y - 160).abs() < 1e-9), isTrue);
    final between = ShapeSnap.recognise(
        wobbly([
          [100, 176],
          [300, 176]
        ], wobble: 0.3),
        ruleSpacing: 32,
        pageHeight: 1024)!;
    expect(between.corners.first.dy, closeTo(176, 1), reason: 'half way between rules');
    final above = ShapeSnap.recognise(
        wobbly([
          [100, 66],
          [300, 66]
        ], wobble: 0.3),
        ruleSpacing: 32,
        pageHeight: 1024)!;
    expect(above.corners.first.dy, closeTo(66, 1), reason: 'no rules above the third');
  });

  test('a held letter stays as written', () {
    // A "0" one rule tall, and a "1".
    expect(ShapeSnap.recognise(wobblyCircle(200, 200, 10, 14)), isNull);
    expect(
        ShapeSnap.recognise(wobbly([
          [200, 100],
          [202, 130]
        ], wobble: 0.3)),
        isNull);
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
      if (hold) await tester.pump(const Duration(milliseconds: 800));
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

    testWidgets('after the snap, dragging resizes the box before lifting', (tester) async {
      final area = await open(tester);
      final o = area.center;
      final g = await tester.createGesture(kind: PointerDeviceKind.stylus, pointer: 31);
      await g.down(o);
      for (final d in const [Offset(150, 3), Offset(152, 100), Offset(-2, 98), Offset(1, 2)]) {
        await g.moveTo(o + d);
      }
      await tester.pump(const Duration(milliseconds: 800)); // hold: snaps
      await g.moveTo(o + const Offset(-60, -40)); // drag the corner out
      final before = c.revision;
      await liftAndSettle(tester, g.up, () => c.revision > before, c: c);
      final pts = c.page.strokes.values.single.points;
      final xs = pts.map((p) => p.x).toList();
      final width = xs.reduce(math.max) - xs.reduce(math.min);
      // 150 screen points drawn, 60 more dragged: the box is wider than drawn.
      final fitted = PageTransform.fit(area.size);
      expect(width * fitted.scale, greaterThan(190));
    });

    testWidgets("a held line's end locks onto another line's end as it follows the Pencil", (tester) async {
      await tester.runAsync(() => c.commitStroke(
          [for (var x = 100.0; x <= 400; x += 10) InkPoint(x, 600, x.round(), pressure: 0.5)],
          tool: 'stylus'));
      final area = await open(tester);
      final t = PageTransform.fit(area.size);
      Offset screen(double x, double y) => area.topLeft + t.toScreen(x, y);
      final g = await tester.createGesture(kind: PointerDeviceKind.stylus, pointer: 32);
      await g.down(screen(100, 300));
      for (var x = 120.0; x <= 300; x += 20) {
        await g.moveTo(screen(x, 300));
      }
      await tester.pump(const Duration(milliseconds: 800)); // hold: snaps to a line
      await g.moveTo(screen(402, 301)); // 2 page units past the other line's end
      await tester.pump();
      final before = c.revision;
      await liftAndSettle(tester, g.up, () => c.revision > before, c: c);
      final drawn = c.page.strokes.values.last.points;
      expect(drawn.last.x, closeTo(400, 1e-6), reason: 'locked onto the end at x 400');
      expect(drawn.last.y, closeTo(300, 1e-6), reason: 'still level');
    });

    testWidgets('the shape switch off: a held box stays as drawn', (tester) async {
      final area = await open(tester);
      c.setSnapShapes(false);
      final pts = await drawLoop(tester, area, hold: true);
      expect(pts.length, lessThan(10));
    });

    testWidgets('draw a box and lift without holding: it stays as drawn', (tester) async {
      final area = await open(tester);
      final pts = await drawLoop(tester, area, hold: false);
      expect(pts.length, lessThan(10));
    });
  });
}
