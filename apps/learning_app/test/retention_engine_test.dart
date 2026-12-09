import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/learning_progress/retention_engine.dart';

import 'test_support.dart';

void main() {
  final fixtures = loadFixtures('retention');

  test('all 7 retention fixtures are present', () => expect(fixtures, hasLength(7)));

  for (final f in fixtures) {
    test('fixture ${f['name']} matches the Python reference', () {
      final rules = Rules.fromJson((f['rules'] as Map).cast<String, dynamic>());
      final engine = ReferenceRetentionEngine(rules, singaporeLocal);
      final events = (f['events'] as List).cast<Map<String, dynamic>>();
      final expected = f['expect_states'] as List;
      final states = <String, ReviewState>{};
      for (var i = 0; i < events.length; i++) {
        final next = engine.schedule(states[events[i]['concept_id']], events[i]);
        if (next != null) states[next.conceptId] = next;
        expect(next?.toJson(), expected[i], reason: 'after event $i');
      }
      final q = (f['queue'] as Map).cast<String, dynamic>();
      final queue = engine.dueQueue(states.values, parseDay(q['today'] as String));
      expect([for (final s in queue) s.conceptId], q['expect']);
    });
  }

  group('rules the fixtures do not pin down', () {
    const engine = ReferenceRetentionEngine(Rules(), singaporeLocal);
    final today = DateTime.utc(2027, 1, 10);
    ReviewState state() => ReviewState(
        conceptId: 'c', rung: 2, due: DateTime.utc(2027, 1, 5), level: ReviewLevel.independent, lastEvidence: DateTime.utc(2027, 1, 1));

    test('postpone moves only the due date, from today when overdue', () {
      final p = engine.postpone(state(), today, days: 2);
      expect(p.due, DateTime.utc(2027, 1, 12));
      expect([p.rung, p.lapses, p.level], [2, 0, ReviewLevel.independent]);
      final future = state().copyWith(due: DateTime.utc(2027, 2, 1));
      expect(engine.postpone(future, today).due, DateTime.utc(2027, 2, 2));
    });

    test('pickItem avoids recent items, falls back to the least recently used', () {
      final s = state().copyWith(recentItems: ['a', 'b', 'c']);
      expect(engine.pickItem(s, ['a', 'b', 'd']), 'd');
      expect(engine.pickItem(s, ['c', 'b', 'a']), 'a');
      expect(engine.pickItem(s, ['x']), 'x');
      expect(engine.pickItem(s, []), isNull);
    });

    test('evidence for another concept is refused', () {
      expect(
          () => engine.schedule(state(), {
                'concept_id': 'other', 'item_id': 'i', 'assessment_type': 'procedural', 'independent': true,
                'verdict': 'correct', 'verification': 'verified', 'observed_on': '2027-01-10',
              }),
          throwsArgumentError);
    });

    Map<String, dynamic> at(String iso) => {
          'concept_id': 'c', 'item_id': 'i', 'assessment_type': 'procedural', 'independent': true,
          'verdict': 'correct', 'verification': 'verified', 'observed_at': iso,
        };

    test('observed_on stays a plain date, untouched by the day start', () {
      final s = engine.schedule(null, {...at('x'), 'observed_on': '2027-01-10', 'observed_at': null});
      expect(s!.due, DateTime.utc(2027, 1, 11));
    });
  });

  group('review day starts at 08:00 device local time', () {
    const sg = ReferenceRetentionEngine(Rules(), singaporeLocal);
    Map<String, dynamic> at(String iso) => {
          'concept_id': 'c', 'item_id': 'i', 'assessment_type': 'procedural', 'independent': true,
          'verdict': 'correct', 'verification': 'verified', 'observed_at': iso,
        };

    test('07:59 is the previous review day, 08:00 starts the new one', () {
      // Singapore 07:59 on Jan 11 is 23:59Z on Jan 10.
      expect(sg.reviewDay(DateTime.utc(2027, 1, 10, 23, 59)), DateTime.utc(2027, 1, 10));
      expect(sg.reviewDay(DateTime.utc(2027, 1, 11, 0, 0)), DateTime.utc(2027, 1, 11));
      expect(sg.reviewDay(DateTime.utc(2027, 1, 11, 15, 59)), DateTime.utc(2027, 1, 11));
      expect(sg.reviewDay(DateTime.utc(2027, 1, 11, 16, 0)), DateTime.utc(2027, 1, 11));
    });

    test('evidence at 23:30 and 07:30 next morning share a day, 08:30 is the next', () {
      // Local 23:30 Jan 10, 07:30 Jan 11, 08:30 Jan 11.
      final night = sg.schedule(null, at('2027-01-10T15:30:00Z'))!;
      final morning = sg.schedule(null, at('2027-01-10T23:30:00Z'))!;
      final later = sg.schedule(null, at('2027-01-11T00:30:00Z'))!;
      expect(night.lastEvidence, DateTime.utc(2027, 1, 10));
      expect(morning.lastEvidence, DateTime.utc(2027, 1, 10));
      expect(later.lastEvidence, DateTime.utc(2027, 1, 11));
      expect(morning.due, night.due);
      expect(later.due, DateTime.utc(2027, 1, 12));
    });

    test('dayStartHour is configurable', () {
      const six = ReferenceRetentionEngine(Rules(dayStartHour: 6), singaporeLocal);
      expect(six.reviewDay(DateTime.utc(2027, 1, 10, 21, 59)), DateTime.utc(2027, 1, 10));
      expect(six.reviewDay(DateTime.utc(2027, 1, 10, 22, 0)), DateTime.utc(2027, 1, 11));
    });

    test('a daylight-saving shift neither skips nor repeats a review day', () {
      // Clocks jump from UTC-5 to UTC-4 at 2027-03-14T07:00Z (02:00 local became 03:00).
      final zone = dstZone(DateTime.utc(2027, 3, 14, 7));
      final days = <DateTime>[];
      var t = DateTime.utc(2027, 3, 12, 0);
      while (t.isBefore(DateTime.utc(2027, 3, 17))) {
        days.add(reviewDayOf(t, toLocal: zone));
        t = t.add(const Duration(minutes: 30));
      }
      final distinct = days.toSet().toList()..sort();
      expect(distinct, [for (var d = 11; d <= 16; d++) DateTime.utc(2027, 3, d)]);
      // Days only move forward, one at a time.
      for (var i = 1; i < days.length; i++) {
        expect(days[i].difference(days[i - 1]).inDays, anyOf(0, 1));
      }
      // The boundary after the shift is 08:00 local, i.e. 12:00Z at UTC-4.
      expect(reviewDayOf(DateTime.utc(2027, 3, 15, 11, 59), toLocal: zone), DateTime.utc(2027, 3, 14));
      expect(reviewDayOf(DateTime.utc(2027, 3, 15, 12, 0), toLocal: zone), DateTime.utc(2027, 3, 15));
      // Interval arithmetic across the shift stays in whole days.
      final e = ReferenceRetentionEngine(const Rules(), zone);
      final s = e.schedule(null, at('2027-03-13T20:00:00Z'))!; // local 15:00 Mar 13
      expect(s.due, DateTime.utc(2027, 3, 14));
      expect(e.postpone(s, DateTime.utc(2027, 3, 14), days: 3).due, DateTime.utc(2027, 3, 17));
    });
  });
}
