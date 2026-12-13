import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/notebook/auto_shape.dart';
import 'package:universal_ink/universal_ink.dart';

void main() {
  group('AutoShapeRecognizer', () {
    test('ignores tiny strokes (< 24 units)', () {
      const tiny = [
        InkPoint(100, 100, 0),
        InkPoint(104, 101, 16),
        InkPoint(108, 102, 32),
        InkPoint(110, 102, 48),
      ];
      expect(AutoShapeRecognizer.recognize(tiny), isNull);
    });

    test('snaps nearly-horizontal line to 0 deg and nearest ruled line', () {
      // Ruled lines are at 96, 128, 160, 192...
      final raw = [
        for (var i = 0; i <= 10; i++) InkPoint(100.0 + i * 20, 158.0 + (i.isOdd ? 1.5 : -1.0), i * 16),
      ];
      final res = AutoShapeRecognizer.recognize(raw, ruleSpacing: 32);
      expect(res, isNotNull);
      expect(res!.kind, RecognizedShapeKind.line);
      expect(res.snapAngleDeg, 0.0);
      expect(res.snapRuleY, 160.0);
      for (final p in res.points) {
        expect(p.y, closeTo(160.0, 0.01));
      }
    });

    test('snaps circular closed stroke to circle', () {
      const cx = 300.0, cy = 300.0, r = 60.0;
      final raw = [
        for (var i = 0; i <= 24; i++)
          InkPoint(
            cx + (r + (i.isEven ? 2 : -2)) * math.cos(2 * math.pi * i / 24),
            cy + (r + (i.isOdd ? 2 : -2)) * math.sin(2 * math.pi * i / 24),
            i * 16,
          ),
      ];
      final res = AutoShapeRecognizer.recognize(raw);
      expect(res, isNotNull);
      expect(res!.kind, RecognizedShapeKind.circle);
      expect(res.points.length, greaterThan(20));
    });

    test('snaps four-corner closed stroke to square or rectangle', () {
      final raw = <InkPoint>[
        for (var i = 0; i <= 6; i++) InkPoint(100.0 + i * 16, 200.0, i * 10),
        for (var i = 1; i <= 6; i++) InkPoint(196.0, 200.0 + i * 16, (6 + i) * 10),
        for (var i = 1; i <= 6; i++) InkPoint(196.0 - i * 16, 296.0, (12 + i) * 10),
        for (var i = 1; i <= 6; i++) InkPoint(100.0, 296.0 - i * 16, (18 + i) * 10),
      ];
      final res = AutoShapeRecognizer.recognize(raw);
      expect(res, isNotNull);
      expect(res!.kind, RecognizedShapeKind.square);
    });

    test('snaps three-corner closed stroke to triangle', () {
      final raw = <InkPoint>[
        for (var i = 0; i <= 6; i++) InkPoint(200.0 + i * 15, 300.0 - i * 20, i * 10),
        for (var i = 1; i <= 6; i++) InkPoint(290.0 + i * 15, 180.0 + i * 20, (6 + i) * 10),
        for (var i = 1; i <= 6; i++) InkPoint(380.0 - i * 30, 300.0, (12 + i) * 10),
      ];
      final res = AutoShapeRecognizer.recognize(raw);
      expect(res, isNotNull);
      expect(res!.kind, RecognizedShapeKind.triangle);
    });

    test('snaps shaft + barb stroke to arrow', () {
      final raw = <InkPoint>[
        for (var i = 0; i <= 10; i++) InkPoint(100.0 + i * 15, 250.0, i * 12),
        const InkPoint(235.0, 238.0, 132),
        const InkPoint(222.0, 228.0, 144),
      ];
      final res = AutoShapeRecognizer.recognize(raw);
      expect(res, isNotNull);
      expect(res!.kind, RecognizedShapeKind.arrow);
    });
  });
}
