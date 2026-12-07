/// Canonical notebook core (the Semantic Notebook Engine): strokes, the append
/// only operation log, page revisions, line objects, question and example
/// regions, crop plans and the crop renderer. Behaviour must match
/// tools/reference_ink.py; test/golden_test.dart replays contracts/fixtures/ops
/// and test/semantic_test.dart replays contracts/fixtures/crops to prove it.
library universal_ink;

export 'src/stroke.dart';
export 'src/notebook_op.dart';
export 'src/page_log.dart';
export 'src/lines.dart';
export 'src/op_store.dart';
export 'src/semantic.dart';
export 'src/crop_renderer.dart';
