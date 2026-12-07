/// Canonical notebook core: strokes, the append only operation log, page
/// revisions and line objects. Behaviour must match tools/reference_ink.py;
/// test/golden_test.dart replays contracts/fixtures/ops/*.json to prove it.
library universal_ink;

export 'src/stroke.dart';
export 'src/notebook_op.dart';
export 'src/page_log.dart';
export 'src/lines.dart';
export 'src/op_store.dart';
