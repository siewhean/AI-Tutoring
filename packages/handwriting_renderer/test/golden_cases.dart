import 'dart:convert';

import 'package:handwriting_renderer/handwriting_renderer.dart';
import 'package:universal_ink/universal_ink.dart';

/// A golden case: a card laid out and played in a fixed region.
class GoldenCase {
  const GoldenCase(this.name, this.region, this.durationMs, this.layout);
  final String name;
  final Bounds region;
  final int durationMs;
  final LaidOutCard Function(AiWritingEngine e, Bounds region) layout;

  Map<String, Object?> build(AiWritingEngine e) {
    final card = layout(e, region);
    final times = e.play(card, durationMs: durationMs).pointTimes;
    return {
      'name': name,
      'region': [region.x0, region.y0, region.x1, region.y1],
      'duration_ms': durationMs,
      'bounds': [card.bounds.x0, card.bounds.y0, card.bounds.x1, card.bounds.y1],
      'caption': card.caption,
      'accessibility_text': card.accessibilityText,
      'strokes': [
        for (var i = 0; i < card.strokes.length; i++)
          [
            for (var j = 0; j < card.strokes[i].length; j++)
              [card.strokes[i][j].x, card.strokes[i][j].y, times[i][j]],
          ],
      ],
    };
  }
}

/// IMPLEMENTATION_PLAN C05: `2y + 4 = 12` in a 300 by 200 region, plus the
/// balance scale under it and a number line, so the templates are pinned too.
final goldenCases = <GoldenCase>[
  GoldenCase('equation_2y_plus_4_eq_12', const Bounds(40, 120, 340, 320), 2400,
      (e, r) => e.layoutCard('EQUATION', '2y + 4 = 12', r)),
  GoldenCase('balance_scale_2y_4_12', const Bounds(40, 120, 340, 320), 1800, (e, r) {
    final eq = e.layoutCard('EQUATION', '2y + 4 = 12', r);
    return e.layoutTemplate('balance_scale', {'a': 2, 'b': 4, 'c': 12, 'v': 'y'}, r,
        caption: 'Both pans of the balance hold the same amount.', top: eq.bounds.y1);
  }),
  GoldenCase('number_line_2_4_12', const Bounds(40, 120, 340, 220), 1500,
      (e, r) => e.layoutTemplate('number_line', {'a': 2, 'b': 4, 'c': 12}, r, caption: 'A number line.')),
];

/// JSON with one key, and one stroke, per line, so a diff shows what moved.
String encodeGolden(Map<String, Object?> g) {
  final b = StringBuffer('{\n');
  final keys = g.keys.toList();
  for (final k in keys) {
    final v = g[k];
    if (k == 'strokes') {
      final strokes = v! as List;
      b.write('  "strokes": [\n');
      for (var i = 0; i < strokes.length; i++) {
        b.write('    ${jsonEncode(strokes[i])}${i == strokes.length - 1 ? '' : ','}\n');
      }
      b.write('  ]');
    } else {
      b.write('  ${jsonEncode(k)}: ${jsonEncode(v)}');
    }
    b.write(k == keys.last ? '\n' : ',\n');
  }
  b.write('}\n');
  return b.toString();
}
