/// Replay (ARCHITECTURE 4.7, AUDIT 4.11 and 4.12): turns the append-only evidence stream into
/// per-concept [ReviewState]s by feeding the events, in stream order, through the retention engine.
/// Pure and deterministic: no clock, no I/O, no hidden state, so replaying the same events always
/// gives the same states.
///
/// A correction (`correction_of`) replaces the event it corrects, in that event's place in the
/// order, and the whole stream is then recomputed from scratch. States are never patched in place.
/// The replacement keeps the corrected event's `observed_at`: the correction fixes what the
/// evidence says, not when the student did the work (the correction's own `observed_at` is only
/// when it was written). A correction of a correction replaces the original event again, and the
/// latest one wins. A correction that names an event this stream does not contain is ignored.
library;

import 'retention_engine.dart';

Map<String, ReviewState> replayEvidence(
  Iterable<Map<String, dynamic>> events, {
  RetentionEngine engine = const ReferenceRetentionEngine(),
}) {
  final all = events.toList();
  final indexOf = <String, int>{};
  for (var i = 0; i < all.length; i++) {
    final id = all[i]['event_id'];
    if (id is String) indexOf[id] = i;
  }

  // The event that finally stands at each position; null where a correction has moved elsewhere.
  final effective = <Map<String, dynamic>?>[...all];
  for (var i = 0; i < all.length; i++) {
    if (all[i]['correction_of'] == null) continue;
    final root = _rootOf(all, indexOf, i);
    if (root == null) {
      effective[i] = null; // dangling correction: nothing to replace
      continue;
    }
    effective[root] = {
      ...all[i],
      'observed_at': all[root]['observed_at'],
      'correction_of': null
    };
    effective[i] = null;
  }

  final states = <String, ReviewState>{};
  for (final e in effective) {
    if (e == null) continue;
    final next = engine.schedule(states[e['concept_id'] as String], e);
    if (next != null) states[next.conceptId] = next;
  }
  return states;
}

/// The original (non-correction) event that the correction at [i] ultimately replaces, following
/// chains of corrections; null when the chain ends at an unknown event or loops.
int? _rootOf(List<Map<String, dynamic>> all, Map<String, int> indexOf, int i) {
  var at = i;
  for (var hops = 0; hops <= all.length; hops++) {
    final ref = all[at]['correction_of'];
    if (ref == null) return at == i ? null : at;
    final next = indexOf[ref];
    if (next == null) return null;
    at = next;
  }
  return null;
}
