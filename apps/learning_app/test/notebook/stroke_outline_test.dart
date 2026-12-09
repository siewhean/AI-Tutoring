import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/notebook/stroke_outline.dart';
import 'package:universal_ink/universal_ink.dart';

/// A circle sampled the way the Pencil reaches Flutter: one point per 16 ms frame.
List<InkPoint> fastLoop({double cx = 200, double cy = 200, double r = 30, int n = 9, double? pressure = 0.5}) => [
      for (var i = 0; i <= n; i++)
        InkPoint(cx + r * math.cos(2 * math.pi * i / n), cy + r * math.sin(2 * math.pi * i / n), i * 16,
            pressure: pressure),
    ];

void main() {
  group('StrokeOutline.samples', () {
    test('passes through every raw sample and adds points between them', () {
      final raw = fastLoop();
      final s = StrokeOutline.samples(raw, 2.5);
      expect(s.length, greaterThan(raw.length * 10));
      for (final p in raw) {
        final nearest = s.map((q) => math.sqrt(math.pow(q.x - p.x, 2) + math.pow(q.y - p.y, 2))).reduce(math.min);
        expect(nearest, lessThan(1e-6));
      }
    });

    test('a 9-point circle becomes round: every spline point is close to the true circle', () {
      final s = StrokeOutline.samples(fastLoop(), 2.5);
      for (final q in s) {
        final r = math.sqrt(math.pow(q.x - 200, 2) + math.pow(q.y - 200, 2));
        expect((r - 30).abs(), lessThan(1.5), reason: 'straight chords would sag to ${30 * math.cos(math.pi / 9)}');
      }
    });

    test('no spline gap is longer than about a page unit', () {
      final s = StrokeOutline.samples(fastLoop(r: 80), 2.5);
      for (var i = 1; i < s.length; i++) {
        final d = math.sqrt(math.pow(s[i].x - s[i - 1].x, 2) + math.pow(s[i].y - s[i - 1].y, 2));
        expect(d, lessThan(1.6));
      }
    });

    test('pressure sets width between 0.55x and 1.45x, and width never jumps', () {
      final pts = [
        for (var i = 0; i < 20; i++) InkPoint(10.0 + i * 5, 50, i * 16, pressure: i.isEven ? 0.0 : 1.0),
      ];
      final s = StrokeOutline.samples(pts, 2.0);
      for (final q in s) {
        expect(q.width, inInclusiveRange(2.0 * 0.55, 2.0 * 1.45));
      }
      for (var i = 1; i < s.length; i++) {
        expect((s[i].width - s[i - 1].width).abs(), lessThan(0.25));
      }
    });

    test('without pressure a fast stroke is a little thinner than a slow one', () {
      List<InkPoint> line(int dtMs) => [for (var i = 0; i < 10; i++) InkPoint(i * 10.0, 0, i * dtMs)];
      double mid(List<InkPoint> p) => StrokeOutline.samples(p, 2.5)[40].width;
      expect(mid(line(4)), lessThan(mid(line(40))));
      expect(mid(line(4)), greaterThan(2.5 * 0.8));
    });

    test('duplicate samples do not break the curve', () {
      final pts = [
        const InkPoint(0, 0, 0),
        const InkPoint(0, 0, 8),
        const InkPoint(10, 0, 16),
        const InkPoint(10, 0, 24),
        const InkPoint(20, 5, 32)
      ];
      final s = StrokeOutline.samples(pts, 2.5);
      expect(s.every((q) => q.x.isFinite && q.y.isFinite && q.width.isFinite), isTrue);
    });
  });

  group('StrokeOutline.path', () {
    test('a dot is a filled circle of the pen width', () {
      final p = StrokeOutline.path([const InkPoint(50, 50, 0)], 2.5);
      expect(p.getBounds().width, closeTo(2.5, 0.01));
      expect(p.contains(const Offset(50, 50)), isTrue);
    });

    test('a straight line covers its centre line and ends, and nothing a pen width away', () {
      final p = StrokeOutline.path([const InkPoint(10, 10, 0), const InkPoint(110, 10, 50)], 4);
      for (var x = 10.0; x <= 110; x += 5) {
        expect(p.contains(Offset(x, 10)), isTrue, reason: 'x=$x');
      }
      expect(p.contains(const Offset(60, 13.5)), isFalse);
      expect(p.contains(const Offset(60, 6.5)), isFalse);
      expect(p.contains(const Offset(111.5, 10)), isTrue, reason: 'round cap');
      expect(p.contains(const Offset(8.5, 10)), isTrue, reason: 'round cap');
    });

    test('a sharp V keeps a filled point with no notch', () {
      final p = StrokeOutline.path([const InkPoint(0, 0, 0), const InkPoint(20, 40, 16), const InkPoint(40, 0, 32)], 3);
      expect(p.contains(const Offset(20, 40)), isTrue);
      expect(p.contains(const Offset(20, 41)), isTrue);
      expect(p.contains(const Offset(20, 30)), isFalse, reason: 'inside of the V stays empty');
    });

    test('a loop that crosses itself fills every crossing (non-zero winding)', () {
      // A figure eight: the centre is crossed twice.
      final pts = [
        for (var i = 0; i <= 24; i++)
          InkPoint(100 + 30 * math.sin(2 * math.pi * i / 24), 100 + 15 * math.sin(4 * math.pi * i / 24), i * 16,
              pressure: 0.5),
      ];
      final p = StrokeOutline.path(pts, 3);
      expect(p.contains(const Offset(100, 100)), isTrue);
    });

    test('live and committed ink are the same shape, so nothing moves on lift', () {
      final pts = fastLoop(n: 14);
      final a = StrokeOutline.samples(pts, 2.5);
      final b = StrokeOutline.samples(List.of(pts), 2.5);
      expect(a.length, b.length);
      for (var i = 0; i < a.length; i++) {
        expect(a[i].x, b[i].x);
        expect(a[i].width, b[i].width);
      }
    });

    test('1,000 handwriting-sized strokes build in under a second', () {
      final rnd = math.Random(7);
      final strokes = <List<InkPoint>>[];
      for (var k = 0; k < 1000; k++) {
        // A digit-sized squiggle: random start, 24 frames of 2 to 6 unit steps.
        var x = 50 + rnd.nextDouble() * 600, y = 50 + rnd.nextDouble() * 900, a = rnd.nextDouble() * 6.28;
        final pts = <InkPoint>[];
        for (var i = 0; i < 24; i++) {
          a += (rnd.nextDouble() - 0.5) * 1.2;
          final step = 2 + rnd.nextDouble() * 4;
          x += step * math.cos(a);
          y += step * math.sin(a);
          pts.add(InkPoint(x, y, i * 16, pressure: rnd.nextDouble()));
        }
        strokes.add(pts);
      }
      final sw = Stopwatch()..start();
      for (final s in strokes) {
        StrokeOutline.path(s, 2.5);
      }
      sw.stop();
      // Built once per stroke and cached; this bounds the cost of opening a full page.
      expect(sw.elapsedMilliseconds, lessThan(1000));
      // ignore: avoid_print
      print('1,000 outlines in ${sw.elapsedMilliseconds} ms (desktop VM, debug)');
    });
  });
}
