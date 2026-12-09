/// The review queue (ARCHITECTURE 5.6): loads the local evidence, replays it, and exposes the
/// due list for today. Postponing changes only a due date and is kept in a separate local log,
/// never in the evidence. Personal data stays on the device (chapter 41); nothing here uses the
/// network.
library;

import 'dart:io';

import 'package:flutter/foundation.dart';

import 'evidence_store.dart';
import 'postpone_log.dart';
import 'replay.dart';
import 'retention_engine.dart';

class ReviewQueueController extends ChangeNotifier {
  /// [directory] holds the postponement log (pass the directory the evidence store uses).
  /// [itemBank] maps a concept ID to the review item IDs available for it. [clock] and
  /// [directory] are injected so tests control time and storage.
  ReviewQueueController({
    required EvidenceStore store,
    required Directory directory,
    Map<String, List<String>> itemBank = const {},
    DateTime Function()? clock,
    RetentionEngine engine = const ReferenceRetentionEngine(),
  })  : _store = store,
        _log = PostponeLog(directory),
        _itemBank = itemBank,
        _clock = clock ?? DateTime.now,
        _engine = engine;

  final EvidenceStore _store;
  final PostponeLog _log;
  final Map<String, List<String>> _itemBank;
  final DateTime Function() _clock;
  final RetentionEngine _engine;

  Map<String, ReviewState> _states = const {};

  /// Today's review day (starts at the rules' day start hour, device local time), as a UTC midnight.
  DateTime get today => _engine.reviewDay(_clock());

  /// Every concept's state after replay and postponements, due or not.
  Map<String, ReviewState> get states => Map.unmodifiable(_states);

  /// Today's due concepts: at most the daily cap, oldest due first (ties by concept ID).
  List<ReviewState> get due => _engine.dueQueue(_states.values, today);

  /// Reads the evidence and the postponement log again and recomputes everything from scratch.
  Future<void> load() async {
    final events = await _store.events().toList();
    final postponements = await _log.read();
    _states = applyPostponements(
        replayEvidence(events, engine: _engine), postponements);
    notifyListeners();
  }

  /// A fresh item for [conceptId]: the first bank item not among its recent items, else the least
  /// recently used one; null when the concept has no bank.
  String? itemFor(String conceptId) {
    final s = _states[conceptId];
    final bank = _itemBank[conceptId];
    return s == null || bank == null ? null : _engine.pickItem(s, bank);
  }

  /// Moves [conceptId]'s due date forward (default: a day past today, or past its due date when
  /// that is later). Rung, level and lapses are untouched and no evidence is written. Returns
  /// false when the concept is unknown.
  Future<bool> postpone(String conceptId, {int days = 1}) async {
    final s = _states[conceptId];
    if (s == null) return false;
    final moved = _engine.postpone(s, today, days: days);
    await _log.append(Postponement(
        conceptId: conceptId, baseDue: s.due, due: moved.due, at: _clock()));
    _states = {..._states, conceptId: moved};
    notifyListeners();
    return true;
  }

  /// Chapter 12: erasable. Removes the evidence and the postponements.
  Future<void> eraseAll() async {
    await _store.eraseAll();
    await _log.erase();
    _states = const {};
    notifyListeners();
  }
}
