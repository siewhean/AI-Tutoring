import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/notebook/align_guides.dart';
import 'package:learning_app/notebook/shape_snap.dart';
import 'package:universal_ink/universal_ink.dart';

Stroke stroke(String id, List<Offset> pts) => Stroke(
    strokeId: id,
    layer: InkLayer.studentInk,
    tool: 'stylus',
    brushVersion: 'pen-2',
    width: 2.5,
    color: '#1C1C1E',
    points: [for (var i = 0; i < pts.length; i++) InkPoint(pts[i].dx, pts[i].dy, i * 8, pressure: 0.5)]);

List<Offset> path(List<Offset> corners, {double step = 5}) {
  final out = <Offset>[];
  for (var i = 0; i < corners.length - 1; i++) {
    final a = corners[i], b = corners[i + 1];
    final n = ((b - a).distance / step).ceil();
    for (var k = 0; k < n; k++) {
      out.add(Offset.lerp(a, b, k / n)!);
    }
  }
  return [...out, corners.last];
}

void main() {
  const w = 768.0, h = 1024.0;
  // A box from (100, 100) to (300, 200), and a level line from (100, 400) to (400, 400).
  final box = stroke(
      'box', path(const [Offset(100, 100), Offset(300, 100), Offset(300, 200), Offset(100, 200), Offset(100, 100)]));
  final line = stroke('line', path(const [Offset(100, 400), Offset(400, 400)]));
  final digit = stroke('7', path(const [Offset(500, 100), Offset(520, 100), Offset(508, 130)]));
  final targets = AlignTargets.of([box, line, digit], pageW: w, pageH: h);

  test('a moving box locks onto an edge within the tolerance and shows a guide spanning both', () {
    final a = targets.box(const Rect.fromLTRB(103, 600, 163, 650), 4);
    expect(a.delta, const Offset(-3, 0));
    expect(a.guides, hasLength(1));
    final g = a.guides.single;
    expect(g.from.dx, 100);
    expect(g.from.dy, 100, reason: 'from the top of the box it lines up with');
    expect(g.to.dy, 650, reason: 'to the bottom of the moving box');
  });

  test('the ink being lined up with is named, so it can be highlighted', () {
    // x 100 is the box's left edge and the line's left end.
    final a = targets.box(const Rect.fromLTRB(103, 600, 163, 650), 4);
    expect(a.targets, {'box', 'line'});
    // Only the page centre: nothing to highlight.
    final b = targets.box(const Rect.fromLTRB(356, 700, 416, 760), 4);
    expect(b.aligned, isTrue);
    expect(b.targets, isEmpty);
    // A line end meeting the line's end.
    final c = targets.point(const Offset(402, 520), 4, y: false);
    expect(c.targets, {'line'});
  });

  test('nothing locks beyond the tolerance', () {
    final a = targets.box(const Rect.fromLTRB(106, 600, 166, 650), 4);
    expect(a.aligned, isFalse);
    expect(a.delta, Offset.zero);
  });

  test('centres line up with centres, and the page centre counts', () {
    // Box centre is x 200; a 60-wide box centred at 202 snaps to it.
    final a = targets.box(const Rect.fromLTRB(172, 600, 232, 650), 4);
    expect(a.delta.dx, -2);
    // Page centre x 384.
    final b = targets.box(const Rect.fromLTRB(356, 700, 416, 760), 4);
    expect(b.delta.dx, -2);
    expect(b.guides.single.from.dy, 0, reason: 'the page centre guide runs the full page');
  });

  test('both ways at once: x and y lock independently', () {
    final a = targets.box(const Rect.fromLTRB(302, 202, 352, 252), 4);
    expect(a.delta, const Offset(-2, -2));
    expect(a.guides, hasLength(2));
  });

  test('writing is not a target: a digit is too small', () {
    final a = targets.box(const Rect.fromLTRB(498, 600, 558, 650), 4);
    expect(a.aligned, isFalse, reason: 'the 7 at x 500 is ignored');
  });

  test("a line's end locks onto another line's end, and only along the axes allowed", () {
    final a = targets.point(const Offset(402, 300), 4);
    expect(a.delta.dx, -2, reason: "the line's end at x 400");
    final level = targets.point(const Offset(402, 398), 4, y: false);
    expect(level.delta, const Offset(-2, 0), reason: 'a level line only slides along itself');
  });

  test('a growing shape scales about its pivot until an edge meets a mark', () {
    // A circle about (600, 600), radius 98: its top edge (502) is 2 below a rule at 500.
    final t = AlignTargets.of([
      stroke('rule', path(const [Offset(450, 500), Offset(750, 500)]))
    ], pageW: w, pageH: h);
    final a = t.scaled(const Rect.fromLTRB(502, 502, 698, 698), const Offset(600, 600), 4);
    expect(a.aligned, isTrue);
    expect(a.scale, closeTo(100 / 98, 1e-9), reason: 'top edge 502 grows to 500');
  });

  test('a level line keeps its x when the angle snaps, so a guide stays true', () {
    final end = ShapeSnap.snapAngle(const Offset(100, 100), const Offset(400, 104));
    expect(end.dx, closeTo(400, 1e-9));
    expect(end.dy, closeTo(100, 1e-9));
  });

  test("a snapped line's handle is its free end; a box's is the corner under the Pencil", () {
    final s = ShapeSnap.recognise([
      for (final p in path(const [Offset(100, 100), Offset(300, 100)])) InkPoint(p.dx, p.dy, 0)
    ])!;
    expect(s.handle(const Offset(300, 100), const Offset(320, 100)), const Offset(320, 100));
    expect(s.lineTo(const Offset(330, 100)).corners.last, const Offset(330, 100));
  });
}
