// Regenerates test/goldens/*.json. Run from packages/handwriting_renderer:
//   dart run tool/make_goldens.dart
// Only after a deliberate change to the glyphs or the layout; the golden test
// fails whenever the output drifts, and the diff shows what moved.
import 'dart:io';

import 'package:handwriting_renderer/handwriting_renderer.dart';

import '../test/golden_cases.dart';

void main() {
  for (final c in goldenCases) {
    File('test/goldens/${c.name}.json').writeAsStringSync(encodeGolden(c.build(AiWritingEngine())));
    stdout.writeln('wrote test/goldens/${c.name}.json');
  }
}
