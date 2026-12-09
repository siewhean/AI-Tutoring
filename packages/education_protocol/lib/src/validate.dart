/// Runtime contract checks for protocol 2.1, the Dart half of
/// contracts/validate.py. JSON Schema covers shape; these functions add the
/// rules that compare fields with each other or with the current page state.
///
/// Every rejection throws [ContractError] with the same stable code as the
/// Python side, and both are tested against contracts/fixtures.
library;

import 'json_schema.dart';
import 'schemas.g.dart';

class ContractError implements Exception {
  ContractError(this.code, [this.detail = '']);
  final String code;
  final String detail;
  @override
  String toString() => detail.isEmpty ? code : '$code: $detail';
}

const terminalPurposes = {'acknowledge', 'fallback'};

const allowedActions = <String, Set<String>>{
  'acknowledge': {'POINT', 'HIGHLIGHT', 'SPEAK'},
  'mark': {'POINT', 'CIRCLE', 'HIGHLIGHT', 'SPEAK', 'ASK', 'WAIT'},
  'clarify': {'POINT', 'HIGHLIGHT', 'SPEAK', 'ASK', 'WAIT'},
  'diagnose': {'POINT', 'CIRCLE', 'HIGHLIGHT', 'SPEAK', 'ASK', 'WAIT'},
  'hint': {'POINT', 'HIGHLIGHT', 'WRITE', 'EQUATION', 'SPEAK', 'ASK', 'WAIT'},
  'example': {'WRITE', 'EQUATION', 'DRAW', 'SPEAK', 'ASK', 'WAIT'},
  'return': {'DRAW', 'RETURN_TO_ORIGINAL', 'POINT', 'SPEAK', 'WAIT'},
  'assessment': {'WRITE', 'EQUATION', 'SPEAK', 'WAIT'},
  'fallback': {'SPEAK', 'WRITE'},
};

/// Where content may be placed for each purpose that allows WRITE, EQUATION or DRAW.
const allowedPlacement = <String, String>{
  'hint': 'concept_note',
  'fallback': 'concept_note',
  'example': 'reserved_example',
  'return': 'reserved_example',
  'assessment': 'reserved_example',
};

const targetKinds = <String, Set<String>>{
  'POINT': {'line', 'question_region'},
  'CIRCLE': {'line'},
  'HIGHLIGHT': {'line', 'question_region'},
  'RETURN_TO_ORIGINAL': {'question_region'},
};

final Map<String, JsonSchema> _schemas = {};

JsonSchema schemaNamed(String name) => _schemas.putIfAbsent(name, () {
      final src = protocolSchemaSources[name];
      if (src == null) throw ArgumentError('no schema named $name');
      return JsonSchema.parse(src);
    });

void checkSchema(String name, Object? doc) {
  try {
    schemaNamed(name).validate(doc);
  } on SchemaError catch (e) {
    throw ContractError('schema', e.toString());
  }
}

typedef Json = Map<String, Object?>;

bool _live(Map<Object?, Object?> obj, num revision) =>
    (obj['created_rev'] as num) <= revision && obj['invalidated_rev'] == null;

/// [ctx] keys: page_id, page_revision, cancel_epoch, pack_sha256,
/// objects {id: {kind, created_rev, invalidated_rev}},
/// cards {id: {version, slots, params?}} where params, when present, maps every
/// slot to its param types {name: "int" | "var" | "position"}; a card
/// reference must then carry exactly those params with values of those types
/// (code card_params).
void validateEnvelope(Json event, Json ctx) {
  checkSchema('lesson-event-2.1.schema.json', event);

  if (event['page_id'] != ctx['page_id'] || event['page_revision'] != ctx['page_revision']) {
    throw ContractError('stale', 'page or revision differs from the current page');
  }
  if (event['cancel_epoch'] != ctx['cancel_epoch']) {
    throw ContractError('epoch', 'event belongs to a cancelled turn');
  }
  if (event['pack_sha256'] != ctx['pack_sha256']) {
    throw ContractError('pack', 'server used a different content pack');
  }

  final actions = (event['actions'] as List).cast<Map<Object?, Object?>>();
  final purpose = event['purpose'] as String;
  final revision = ctx['page_revision'] as num;
  final objects = ctx['objects'] as Map;
  final cards = ctx['cards'] as Map;

  for (var i = 0; i < actions.length; i++) {
    if (actions[i]['seq'] != i + 1) {
      throw ContractError('sequence', 'seq must run 1..n with no gaps');
    }
  }
  for (var i = 1; i < actions.length; i++) {
    if ((actions[i]['start_ms'] as num) < (actions[i - 1]['start_ms'] as num)) {
      throw ContractError('timing', 'start_ms must not decrease');
    }
  }

  final asks = actions.where((a) => a['type'] == 'ASK').length;
  final waits = actions.where((a) => a['type'] == 'WAIT').length;
  if (asks > 1 || waits > 1) {
    throw ContractError('wait_barrier', 'at most one ASK and one WAIT per group');
  }

  for (var i = 0; i < actions.length; i++) {
    final a = actions[i];
    final kind = a['type'] as String;
    if (!allowedActions[purpose]!.contains(kind)) {
      throw ContractError('purpose_action', '$kind not allowed for purpose $purpose');
    }

    if (a.containsKey('target_id')) {
      final id = a['target_id'] as String;
      final obj = objects[id] as Map?;
      if (obj == null) throw ContractError('unknown_target', id);
      if (!_live(obj, revision)) throw ContractError('dead_target', id);
      if (!targetKinds[kind]!.contains(obj['kind'])) {
        throw ContractError('target_kind', '$kind cannot target ${obj['kind']}');
      }
    }

    if (a.containsKey('region_id')) {
      final id = a['region_id'] as String;
      final reg = objects[id] as Map?;
      if (reg == null || reg['kind'] != 'example_region' || !_live(reg, revision)) {
        throw ContractError('unknown_region', id);
      }
    }

    if (a.containsKey('placement') && a['placement'] != allowedPlacement[purpose]) {
      throw ContractError('placement', '${a['placement']} not allowed for purpose $purpose');
    }

    if (a.containsKey('card')) {
      final ref = a['card'] as Map;
      final card = cards[ref['id']] as Map?;
      if (card == null || card['version'] != ref['version'] || !(card['slots'] as List).contains(ref['slot'])) {
        throw ContractError('unknown_card', '${ref['id']} v${ref['version']} ${ref['slot']}');
      }
      if (card.containsKey('params')) {
        final spec = ((card['params'] as Map)[ref['slot']] as Map?) ?? const {};
        checkCardParams(ref, spec);
      }
    }

    if (kind == 'ASK') {
      final nxt = i + 1 < actions.length ? actions[i + 1] : null;
      if (nxt == null || nxt['type'] != 'WAIT' || nxt['checkpoint_id'] != a['checkpoint_id']) {
        throw ContractError('ask_wait', 'ASK must be followed by a WAIT with the same checkpoint');
      }
    }

    if (kind == 'WAIT' && i != actions.length - 1) {
      throw ContractError('wait_barrier', 'WAIT must be the last action');
    }
  }

  if (!terminalPurposes.contains(purpose) && actions.last['type'] != 'WAIT') {
    throw ContractError('group_end', 'a $purpose group must end with WAIT');
  }
}

final _var = RegExp(r'^[a-z]$');

/// A renderer given a missing param shows a raw placeholder, and an extra one
/// is a channel the pack did not approve (D12). Same key set, and each value
/// of its declared type.
void checkCardParams(Map<Object?, Object?> ref, Map<Object?, Object?> spec) {
  final params = ref['params'] as Map;
  final slot = ref['slot'];
  final have = params.keys.toSet();
  final want = spec.keys.toSet();
  if (have.length != want.length || !have.containsAll(want)) {
    throw ContractError('card_params', '$slot: params ${_sorted(have)} but the pack declares ${_sorted(want)}');
  }
  for (final entry in spec.entries) {
    final name = entry.key;
    final v = params[name];
    switch (entry.value) {
      case 'int' || 'position':
        if (v is! int) throw ContractError('card_params', '$slot.$name must be an integer');
      case 'var':
        if (v is! String || !_var.hasMatch(v)) {
          throw ContractError('card_params', '$slot.$name must be one lower case letter');
        }
      default:
        throw ContractError('card_params', '$slot.$name has unknown type ${entry.value}');
    }
  }
}

List<String> _sorted(Set<Object?> s) => s.map((e) => '$e').toList()..sort();

/// The turn route's 200 body: {envelope, verdict?}. The verdict is checked by
/// the turn-response schema; the envelope by [validateEnvelope] when a context
/// is given.
void validateTurnResponse(Json body, [Json? ctx]) {
  checkSchema('turn-response-2.1.schema.json', body);
  if (ctx != null) validateEnvelope((body['envelope'] as Map).cast<String, Object?>(), ctx);
}

void validateStroke(Json stroke) {
  checkSchema('ink-stroke-2.1.schema.json', stroke);
  final size = stroke['page_size'] as Map;
  final w = size['width'] as num, h = size['height'] as num;
  num lastT = -1;
  for (final p in (stroke['points'] as List).cast<Map<Object?, Object?>>()) {
    final x = p['x'] as num, y = p['y'] as num, t = p['t_ms'] as num;
    if (x > w || y > h) throw ContractError('out_of_page', 'point ($x, $y) outside $w x $h');
    if (t < lastT) throw ContractError('time_order', 't_ms decreased within a stroke');
    lastT = t;
  }
}

void validateEvidence(Json event, Set<String> earlierEventIds) {
  checkSchema('learning-evidence-2.1.schema.json', event);
  final ref = event['correction_of'];
  if (ref != null) {
    if (ref == event['event_id']) {
      throw ContractError('self_correction', 'an event cannot correct itself');
    }
    if (!earlierEventIds.contains(ref)) throw ContractError('unknown_correction', '$ref');
  }
}

void validateTurnRequest(Json req, Set<String> liveObjectIds) {
  checkSchema('turn-request-2.1.schema.json', req);
  final crop = req['crop'] as Map?;
  if (crop != null) {
    for (final e in (crop['labels'] as Map).entries) {
      if (!liveObjectIds.contains(e.value)) throw ContractError('dead_target', '${e.key} -> ${e.value}');
    }
  }
  final q = (req['question'] as Map)['object_id'];
  if (!liveObjectIds.contains(q)) throw ContractError('dead_target', '$q');
  for (final reg in (req['offered_regions'] as List).cast<Map<Object?, Object?>>()) {
    if (!liveObjectIds.contains(reg['id'])) throw ContractError('unknown_region', '${reg['id']}');
  }
}
