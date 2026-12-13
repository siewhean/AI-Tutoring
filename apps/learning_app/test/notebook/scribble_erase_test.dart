import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/notebook/scribble_erase.dart';
import 'package:universal_ink/universal_ink.dart';

void main() {
  group('ScribbleEraseDetector', () {
    final targetStroke = Stroke(
      strokeId: 's-target',
      layer: InkLayer.studentInk,
      tool: 'stylus',
      brushVersion: 'pen-2',
      width: 2.5,
      color: '#1C1C1E',
      points: const [
        InkPoint(200, 200, 0),
        InkPoint(240, 200, 16),
        InkPoint(280, 200, 32),
      ],
    );

    test('detects rapid back-and-forth scribble over existing stroke', () {
      final scribble = <InkPoint>[];
      var t = 0;
      for (var pass = 0; pass < 5; pass++) {
        final y = 192.0 + pass * 4.0;
        if (pass.isEven) {
          for (var x = 195.0; x <= 285.0; x += 15.0) {
            scribble.add(InkPoint(x, y, t));
            t += 8;
          }
        } else {
          for (var x = 285.0; x >= 195.0; x -= 15.0) {
            scribble.add(InkPoint(x, y, t));
            t += 8;
          }
        }
      }
      final hits = ScribbleEraseDetector.detect(scribble, [targetStroke]);
      expect(hits, {'s-target'});
    });

    test('does not false-trigger on normal digit like 3', () {
      final digit3 = <InkPoint>[
        for (var i = 0; i < 6; i++) InkPoint(200.0 + i * 4, 190.0 + i * 2, i * 16),
        for (var i = 0; i < 6; i++) InkPoint(220.0 - i * 3, 200.0 + i * 2, (6 + i) * 16),
        for (var i = 0; i < 6; i++) InkPoint(205.0 + i * 4, 212.0 + i * 3, (12 + i) * 16),
        for (var i = 0; i < 6; i++) InkPoint(221.0 - i * 4, 227.0 + i * 2, (18 + i) * 16),
      ];
      expect(ScribbleEraseDetector.detect(digit3, [targetStroke]), isEmpty);
    });
  });
}
