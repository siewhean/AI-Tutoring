import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/notebook/ink_smoothing.dart';
import 'package:universal_ink/universal_ink.dart';

void main() {
  group('InkSmoother', () {
    test('leaves short strokes (< 4 points) and zero strength untouched', () {
      const short = [InkPoint(10, 20, 0), InkPoint(50, 40, 16), InkPoint(90, 60, 32)];
      expect(InkSmoother.smooth(short, strength: 0.8), short);

      final four = [for (var i = 0; i < 6; i++) InkPoint(10.0 + i * 5, 20.0 + (i.isOdd ? 4 : -4), i * 16)];
      expect(InkSmoother.smooth(four, strength: 0.0), four);
    });

    test('reduces high-frequency hand jitter while preserving endpoints', () {
      final raw = [
        for (var i = 0; i <= 20; i++)
          InkPoint(
            50.0 + i * 10,
            200.0 + (i == 0 || i == 20 ? 0.0 : (i.isEven ? 6.0 : -6.0)),
            i * 16,
          ),
      ];
      final smoothed = InkSmoother.smooth(raw, strength: 0.85);
      expect(smoothed.length, raw.length);
      expect(smoothed.first.x, raw.first.x);
      expect(smoothed.first.y, raw.first.y);
      expect(smoothed.last.x, raw.last.x);
      expect(smoothed.last.y, raw.last.y);

      double deviation(List<InkPoint> pts) => pts.fold<double>(0.0, (s, p) => s + (p.y - 200.0).abs());
      expect(deviation(smoothed), lessThan(deviation(raw) * 0.5));
    });

    test('preserves sharp corners on digits like 7 or V', () {
      final vStroke = [
        for (var i = 0; i < 6; i++) InkPoint(100.0 + i * 6, 100.0 + i * 10, i * 16), // down-right
        for (var i = 1; i <= 6; i++) InkPoint(130.0 + i * 6, 150.0 - i * 10, (5 + i) * 16), // sharp turn up-right
      ];
      final smoothed = InkSmoother.smooth(vStroke, strength: 0.9);
      // Corner apex at index 5 (130, 150) should remain crisp.
      expect(math.sqrt(math.pow(smoothed[5].x - 130.0, 2) + math.pow(smoothed[5].y - 150.0, 2)), lessThan(1.0));
    });

    test('clamps output coordinates to page bounds', () {
      final raw = [
        const InkPoint(-10, -5, 0),
        const InkPoint(400, 500, 16),
        const InkPoint(500, 500, 32),
        const InkPoint(900, 1200, 48),
      ];
      final smoothed = InkSmoother.smooth(raw, strength: 0.5);
      for (final p in smoothed) {
        expect(p.x, inInclusiveRange(0.0, 768.0));
        expect(p.y, inInclusiveRange(0.0, 1024.0));
      }
    });
  });
}
