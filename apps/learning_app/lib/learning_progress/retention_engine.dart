/// Dart port of tools/reference_retention.py (ARCHITECTURE 4.7). Pure and deterministic: dates are
/// passed in, there is no clock, and only integer day arithmetic is used (all dates are UTC
/// midnights). It must match the Python reference on contracts/fixtures/retention/*.json.
library;

enum ReviewLevel {
  unknown,
  emerging,
  independent,
  delayed;

  static ReviewLevel parse(String s) => values.firstWhere((l) => l.name == s);
}

/// The calendar day of [d] as a UTC midnight, so day arithmetic never meets a DST shift.
DateTime dayOf(DateTime d) => DateTime.utc(d.year, d.month, d.day);

/// Converts an instant to local wall time. Only the year..microsecond fields of the result are read,
/// so a test can return any DateTime whose fields show the wall clock it wants to simulate.
typedef LocalTime = DateTime Function(DateTime instant);

DateTime _deviceLocal(DateTime instant) => instant.toLocal();

/// The one place an instant becomes a review day: the local wall time minus [dayStartHour] hours,
/// then its calendar date, as a UTC midnight. The shift is done on the wall-clock fields in UTC
/// arithmetic, so a daylight-saving change in the zone can never skip or repeat a day.
DateTime reviewDayOf(DateTime instant, {int dayStartHour = 8, LocalTime toLocal = _deviceLocal}) {
  final l = toLocal(instant);
  final wall = DateTime.utc(l.year, l.month, l.day, l.hour, l.minute, l.second, l.millisecond, l.microsecond);
  return dayOf(wall.subtract(Duration(hours: dayStartHour)));
}

DateTime parseDay(String iso) {
  final d = DateTime.parse(iso);
  return DateTime.utc(d.year, d.month, d.day);
}

String formatDay(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

DateTime _addDays(DateTime d, int days) => DateTime.utc(d.year, d.month, d.day + days);

int _daysBetween(DateTime later, DateTime earlier) => later.difference(earlier).inDays;

class ReviewState {
  const ReviewState({
    required this.conceptId,
    required this.rung,
    required this.due,
    required this.level,
    this.recentItems = const [],
    this.lapses = 0,
    this.lastEvidence,
  });

  final String conceptId;

  /// Index into [Rules.ladder]; -1 before any independent success.
  final int rung;
  final DateTime due;
  final ReviewLevel level;
  final List<String> recentItems;
  final int lapses;

  /// The day of the latest evidence that changed this state.
  final DateTime? lastEvidence;

  ReviewState copyWith({
    int? rung,
    DateTime? due,
    ReviewLevel? level,
    List<String>? recentItems,
    int? lapses,
    DateTime? lastEvidence,
  }) =>
      ReviewState(
        conceptId: conceptId,
        rung: rung ?? this.rung,
        due: due ?? this.due,
        level: level ?? this.level,
        recentItems: recentItems ?? this.recentItems,
        lapses: lapses ?? this.lapses,
        lastEvidence: lastEvidence ?? this.lastEvidence,
      );

  /// Same shape as `state_to_json` in the Python reference.
  Map<String, dynamic> toJson() => {
        'concept_id': conceptId,
        'rung': rung,
        'due': formatDay(due),
        'level': level.name,
        'recent_items': List<String>.of(recentItems),
        'lapses': lapses,
        'last_evidence': lastEvidence == null ? null : formatDay(lastEvidence!),
      };

  factory ReviewState.fromJson(Map<String, dynamic> j) => ReviewState(
        conceptId: j['concept_id'] as String,
        rung: j['rung'] as int,
        due: parseDay(j['due'] as String),
        level: ReviewLevel.parse(j['level'] as String),
        recentItems: (j['recent_items'] as List).cast<String>(),
        lapses: j['lapses'] as int,
        lastEvidence: j['last_evidence'] == null ? null : parseDay(j['last_evidence'] as String),
      );

  @override
  String toString() => 'ReviewState(${toJson()})';
}

class Rules {
  const Rules({
    this.ladder = const [1, 3, 7, 14, 30, 60, 90],
    this.dailyCap = 5,
    this.recentWindow = 3,
    this.dayStartHour = 8,
  });

  /// Chapter 12 illustrative intervals, days.
  final List<int> ladder;
  final int dailyCap;
  final int recentWindow;

  /// A review day starts at this hour of device local time (owner decision, docs/decisions.md).
  final int dayStartHour;

  factory Rules.fromJson(Map<String, dynamic> j) => Rules(
        ladder: (j['ladder'] as List).cast<int>(),
        dailyCap: j['daily_cap'] as int,
        recentWindow: j['recent_window'] as int,
        dayStartHour: (j['day_start_hour'] as int?) ?? 8,
      );
}

abstract class RetentionEngine {
  /// [evidence] carries concept_id, item_id, assessment_type, independent, verdict, verification and a
  /// day: `observed_on` (YYYY-MM-DD) as in the fixtures, or else the review day of a stored event's
  /// `observed_at` (see [reviewDay]). Same results as the Python reference.
  ReviewState? schedule(ReviewState? current, Map<String, dynamic> evidence);

  /// The review day (a UTC midnight date) that [instant] falls in.
  DateTime reviewDay(DateTime instant);

  /// At most [cap] (default: the rules' daily cap) due states, oldest due first, ties by concept ID.
  List<ReviewState> dueQueue(Iterable<ReviewState> states, DateTime today, {int? cap});
  ReviewState postpone(ReviewState s, DateTime today, {int days = 1});
  String? pickItem(ReviewState s, List<String> bankItemIds);
}

class ReferenceRetentionEngine implements RetentionEngine {
  const ReferenceRetentionEngine([this.rules = const Rules(), this.toLocal = _deviceLocal]);

  final Rules rules;

  /// Instant to local wall time; injected so tests can simulate a time zone.
  final LocalTime toLocal;

  @override
  DateTime reviewDay(DateTime instant) =>
      reviewDayOf(instant, dayStartHour: rules.dayStartHour, toLocal: toLocal);

  List<String> _recent(List<String> items, String itemId) {
    final kept = [...items.where((i) => i != itemId), itemId];
    if (rules.recentWindow <= 0) return const [];
    return kept.length > rules.recentWindow ? kept.sublist(kept.length - rules.recentWindow) : kept;
  }

  @override
  ReviewState? schedule(ReviewState? current, Map<String, dynamic> evidence) {
    final verification = evidence['verification'];
    final verdict = evidence['verdict'];
    if ((verification != 'verified' && verification != 'reviewed') || verdict == 'unknown') return current;
    final conceptId = evidence['concept_id'] as String;
    if (current != null && conceptId != current.conceptId) {
      throw ArgumentError('evidence for another concept');
    }
    final observedOn = _observedDay(evidence);
    final tomorrow = _addDays(observedOn, 1);
    final state = current ?? ReviewState(conceptId: conceptId, rung: -1, due: tomorrow, level: ReviewLevel.unknown);
    final recent = _recent(state.recentItems, evidence['item_id'] as String);
    if (evidence['independent'] != true) {
      final level = state.level == ReviewLevel.unknown ? ReviewLevel.emerging : state.level;
      return state.copyWith(due: tomorrow, level: level, recentItems: recent, lastEvidence: observedOn);
    }
    if (verdict != 'correct') {
      return state.copyWith(
        rung: 0,
        due: tomorrow,
        level: ReviewLevel.emerging,
        recentItems: recent,
        lapses: state.lapses + 1,
        lastEvidence: observedOn,
      );
    }
    final type = evidence['assessment_type'];
    final step = type == 'transfer' ? 2 : 1;
    final top = rules.ladder.length - 1;
    final climbed = (state.rung < -1 ? -1 : state.rung) + step;
    final rung = climbed > top ? top : climbed;
    final last = state.lastEvidence;
    final later = last != null && _daysBetween(observedOn, last) >= 1;
    final level = type == 'retrieval' && later ? ReviewLevel.delayed : ReviewLevel.independent;
    return state.copyWith(
      rung: rung,
      due: _addDays(observedOn, rules.ladder[rung]),
      level: level,
      recentItems: recent,
      lastEvidence: observedOn,
    );
  }

  DateTime _observedDay(Map<String, dynamic> e) {
    final on = e['observed_on'];
    if (on is String) return parseDay(on);
    final at = e['observed_at'];
    if (at is String) return reviewDay(DateTime.parse(at));
    throw ArgumentError('evidence needs observed_on or observed_at');
  }

  @override
  List<ReviewState> dueQueue(Iterable<ReviewState> states, DateTime today, {int? cap}) {
    final t = dayOf(today);
    final due = states.where((s) => !s.due.isAfter(t)).toList()
      ..sort((a, b) {
        final c = a.due.compareTo(b.due);
        return c != 0 ? c : a.conceptId.compareTo(b.conceptId);
      });
    final n = cap ?? rules.dailyCap;
    return due.length > n ? due.sublist(0, n < 0 ? 0 : n) : due;
  }

  /// Postponing without penalty (chapter 12): only the due date moves.
  @override
  ReviewState postpone(ReviewState s, DateTime today, {int days = 1}) {
    final t = dayOf(today);
    final base = s.due.isAfter(t) ? s.due : t;
    return s.copyWith(due: _addDays(base, days));
  }

  /// The first bank item, in bank order, that is not recent; when every item is recent, the least
  /// recently used one.
  @override
  String? pickItem(ReviewState s, List<String> bankItemIds) {
    for (final id in bankItemIds) {
      if (!s.recentItems.contains(id)) return id;
    }
    for (final id in s.recentItems) {
      if (bankItemIds.contains(id)) return id;
    }
    return null;
  }
}
