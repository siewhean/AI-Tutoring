/// AI writing and layout engine (C05, ARCHITECTURE 4.5): a fixed set of
/// centreline glyphs, deterministic layout of a card's text inside a region,
/// the `balance_scale` and `number_line` templates, arc length playback with
/// one clock for ink and cursor, and commits to the `ai_teaching` layer only.
/// Pure Dart, so every rule is tested without a device.
library handwriting_renderer;

export 'src/engine.dart';
export 'src/glyphs.dart';
export 'src/layout.dart';
export 'src/templates.dart';
export 'src/timeline.dart';
