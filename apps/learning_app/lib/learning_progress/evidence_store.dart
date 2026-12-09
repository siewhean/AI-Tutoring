/// Evidence store (ARCHITECTURE 4.6): the append-only local log of learning evidence events,
/// schema learning-evidence-2.1. Events are immutable; a correction is a new event that names the
/// earlier one. `independent`, `assistance_count`, `assistance_source` and `assessment_type` are
/// copied from the server verdict and never from a UI flag. Data stays on the device (chapter 41).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:education_protocol/education_protocol.dart';

/// Thrown when an event fails `validateEvidence` (or the verdict cannot be turned into an event).
/// Nothing is written when this is thrown.
class EvidenceRejected implements Exception {
  EvidenceRejected(this.code, [this.detail = '']);

  /// A [ContractError] code (`schema`, `unknown_correction`, `self_correction`) or `bad_verdict`.
  final String code;
  final String detail;

  @override
  String toString() => detail.isEmpty ? 'EvidenceRejected($code)' : 'EvidenceRejected($code: $detail)';
}

abstract class EvidenceStore {
  Future<Map<String, dynamic>> appendFromVerdict(Map<String, dynamic> verdict, {required DateTime observedAt});
  Future<Map<String, dynamic>> appendCorrection(String correctedEventId, Map<String, dynamic> verdict);
  Stream<Map<String, dynamic>> events({String? conceptId}); // learning-evidence-2.1, append only
  Future<void> eraseAll(); // chapter 12: correctable and erasable
}

/// The only verdict fields that reach an event. Anything else on the verdict (such as the student's
/// answer text) is dropped, so it never lands in the long-lived log.
const _copiedFromVerdict = [
  'turn_id',
  'verdict_id',
  'concept_id',
  'item_id',
  'item_version',
  'assessment_type',
  'independent',
  'assistance_count',
  'assistance_source',
  'verdict',
  'verification',
  'policy_version',
  'rubric_version',
];

/// JSON Lines file `evidence.jsonl` under [directory]. Appends are serialised, flushed, and checked
/// against the schema and correction rules first, so a rejected event leaves the file untouched.
class FileEvidenceStore implements EvidenceStore {
  FileEvidenceStore(Directory directory, {DateTime Function()? clock, Random? random})
      : _file = File('${directory.path}/evidence.jsonl'),
        _clock = clock ?? DateTime.now,
        _random = random ?? Random.secure();

  final File _file;
  final DateTime Function() _clock;
  final Random _random;
  Future<void> _tail = Future.value();

  @override
  Future<Map<String, dynamic>> appendFromVerdict(Map<String, dynamic> verdict, {required DateTime observedAt}) =>
      _append(verdict, observedAt, null);

  @override
  Future<Map<String, dynamic>> appendCorrection(String correctedEventId, Map<String, dynamic> verdict) =>
      _append(verdict, _clock(), correctedEventId);

  @override
  Stream<Map<String, dynamic>> events({String? conceptId}) async* {
    await _tail;
    for (final e in await _readAll()) {
      if (conceptId == null || e['concept_id'] == conceptId) yield e;
    }
  }

  @override
  Future<void> eraseAll() => _locked(() async {
        if (await _file.exists()) await _file.delete();
      });

  Future<T> _locked<T>(Future<T> Function() body) {
    final done = Completer<T>();
    final prev = _tail;
    _tail = done.future.then<void>((_) {}, onError: (_) {});
    prev.then((_) async {
      try {
        done.complete(await body());
      } catch (e, st) {
        done.completeError(e, st);
      }
    });
    return done.future;
  }

  Future<Map<String, dynamic>> _append(Map<String, dynamic> verdict, DateTime observedAt, String? correctionOf) =>
      _locked(() async {
        final earlier = await _readAll();
        final event = <String, dynamic>{
          'schema_version': '2.1',
          'event_id': _newId(earlier.map((e) => e['event_id'] as String).toSet()),
          for (final k in _copiedFromVerdict) k: verdict[k],
          'observed_at': observedAt.toUtc().toIso8601String(),
          'correction_of': correctionOf,
        };
        try {
          validateEvidence(event, {for (final e in earlier) e['event_id'] as String});
        } on ContractError catch (e) {
          throw EvidenceRejected(e.code, e.detail);
        } on SchemaError catch (e) {
          throw EvidenceRejected('schema', e.toString());
        }
        await _file.parent.create(recursive: true);
        await _file.writeAsString('${jsonEncode(event)}\n', mode: FileMode.append, flush: true);
        return Map<String, dynamic>.of(event);
      });

  Future<List<Map<String, dynamic>>> _readAll() async {
    if (!await _file.exists()) return const [];
    final lines = (await _file.readAsString()).split('\n').where((l) => l.trim().isNotEmpty).toList();
    final out = <Map<String, dynamic>>[];
    for (var i = 0; i < lines.length; i++) {
      try {
        out.add((jsonDecode(lines[i]) as Map).cast<String, dynamic>());
      } on FormatException {
        // A torn final line from an interrupted write is ignored; damage anywhere else is real.
        if (i != lines.length - 1) rethrow;
      }
    }
    return out;
  }

  String _newId(Set<String> taken) {
    while (true) {
      final id = 'ev-${[for (var i = 0; i < 16; i++) _random.nextInt(256).toRadixString(16).padLeft(2, '0')].join()}';
      if (!taken.contains(id)) return id;
    }
  }
}
