/// Postponements (chapter 12: postpone without penalty). A small append-only JSON Lines file,
/// `postponements.jsonl`, kept beside the evidence file. It is not evidence and never touches
/// it: a postponement only moves a concept's due date.
///
/// Each entry records the due date it moved from (`base_due`) and the one it moved to (`due`).
/// When the log is applied to replayed states an entry counts only while the state still has
/// that `base_due`, so any later evidence or correction that changes the due date supersedes the
/// postponement instead of being overridden by it.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'retention_engine.dart';

class Postponement {
  const Postponement(
      {required this.conceptId,
      required this.baseDue,
      required this.due,
      required this.at});

  final String conceptId;
  final DateTime baseDue;
  final DateTime due;

  /// When the student postponed (informational only).
  final DateTime at;

  Map<String, dynamic> toJson() => {
        'concept_id': conceptId,
        'base_due': formatDay(baseDue),
        'due': formatDay(due),
        'at': at.toUtc().toIso8601String(),
      };

  factory Postponement.fromJson(Map<String, dynamic> j) => Postponement(
        conceptId: j['concept_id'] as String,
        baseDue: parseDay(j['base_due'] as String),
        due: parseDay(j['due'] as String),
        at: DateTime.parse(j['at'] as String),
      );
}

class PostponeLog {
  PostponeLog(Directory directory)
      : _file = File('${directory.path}/postponements.jsonl');

  final File _file;
  Future<void> _tail = Future.value();

  Future<List<Postponement>> read() async {
    await _tail;
    return _readAll();
  }

  Future<void> append(Postponement p) => _locked(() async {
        await _file.parent.create(recursive: true);
        await _file.writeAsString('${jsonEncode(p.toJson())}\n',
            mode: FileMode.append, flush: true);
      });

  Future<void> erase() => _locked(() async {
        if (await _file.exists()) await _file.delete();
      });

  Future<void> _locked(Future<void> Function() body) {
    final done = Completer<void>();
    final prev = _tail;
    _tail = done.future.then<void>((_) {}, onError: (_) {});
    prev.then((_) async {
      try {
        await body();
        done.complete();
      } catch (e, st) {
        done.completeError(e, st);
      }
    });
    return done.future;
  }

  Future<List<Postponement>> _readAll() async {
    if (!await _file.exists()) return const [];
    final lines = (await _file.readAsString())
        .split('\n')
        .where((l) => l.trim().isNotEmpty)
        .toList();
    final out = <Postponement>[];
    for (var i = 0; i < lines.length; i++) {
      try {
        out.add(Postponement.fromJson(
            (jsonDecode(lines[i]) as Map).cast<String, dynamic>()));
      } on FormatException {
        // A torn final line from an interrupted write is ignored; damage anywhere else is real.
        if (i != lines.length - 1) rethrow;
      }
    }
    return out;
  }
}

/// [states] with the [postponements] applied in order. Only the due date can change.
Map<String, ReviewState> applyPostponements(
    Map<String, ReviewState> states, Iterable<Postponement> postponements) {
  final out = Map<String, ReviewState>.of(states);
  for (final p in postponements) {
    final s = out[p.conceptId];
    if (s != null && s.due == p.baseDue) {
      out[p.conceptId] = s.copyWith(due: p.due);
    }
  }
  return out;
}
