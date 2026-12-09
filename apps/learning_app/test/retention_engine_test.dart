import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/learning_progress/retention_engine.dart';

import 'test_support.dart';

void main() {
  final fixtures = loadFixtures('retention');

  test('all 7 retention fixtures are present', () => expect(fixtures, hasLength(7)));

  for (final f in fixtures) {
    test('fixture ${f['name']} matches the Python reference', () {
      final rules = Rules.fromJson((f['rules'] as Map).cast<String, dynamic>());
      final engine = ReferenceRetentionEngine(rules);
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
    const engine = ReferenceRetentionEngine();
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

    test('a stored event day comes from observed_at in UTC', () {
      final s = engine.schedule(null, {
        'concept_id': 'c', 'item_id': 'i', 'assessment_type': 'procedural', 'independent': true,
        'verdict': 'correct', 'verification': 'verified', 'observed_at': '2027-01-10T23:30:00Z',
      });
      expect(s!.due, DateTime.utc(2027, 1, 11));
    });
  });
}
