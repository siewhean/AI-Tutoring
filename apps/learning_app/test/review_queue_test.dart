import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/learning_progress/evidence_store.dart';
import 'package:learning_app/learning_progress/replay.dart';
import 'package:learning_app/learning_progress/retention_engine.dart';
import 'package:learning_app/learning_progress/review_queue.dart';

import 'test_support.dart';

const concept = 'math.algebra.linear.inverse_ops';

/// A stored-event shaped map (observed_at, event_id) the retention engine and replay accept.
Map<String, dynamic> ev(
  String id,
  String day, {
  String conceptId = concept,
  String item = 'q-1',
  String type = 'retrieval',
  bool independent = true,
  String verdict = 'correct',
  String? correctionOf,
}) =>
    {
      'event_id': id,
      'concept_id': conceptId,
      'item_id': item,
      'assessment_type': type,
      'independent': independent,
      'assistance_count': independent ? 0 : 2,
      'verdict': verdict,
      'verification': 'verified',
      'observed_at': '${day}T09:00:00.000Z',
      'correction_of': correctionOf,
    };

Map<String, dynamic> stateJson(Map<String, ReviewState> s, [String c = concept]) => s[c]!.toJson();

/// Replay pinned to Singapore time so results do not depend on the machine's zone.
Map<String, ReviewState> replaySg(Iterable<Map<String, dynamic>> events) =>
    replayEvidence(events, engine: const ReferenceRetentionEngine(Rules(), singaporeLocal));

void main() {
  group('replay', () {
    final fixtures = loadFixtures('retention');

    for (final f in fixtures) {
      test('matches retention fixture ${f['name']} after every event', () {
        final rules = Rules.fromJson((f['rules'] as Map).cast<String, dynamic>());
        final engine = ReferenceRetentionEngine(rules, singaporeLocal);
        final events = (f['events'] as List).cast<Map<String, dynamic>>();
        final expected = f['expect_states'] as List;
        for (var i = 0; i < events.length; i++) {
          final states = replayEvidence(events.take(i + 1), engine: engine);
          expect(states[events[i]['concept_id']]?.toJson(), expected[i], reason: 'after event $i');
        }
        final q = (f['queue'] as Map).cast<String, dynamic>();
        final all = replayEvidence(events, engine: engine);
        final due = engine.dueQueue(all.values, parseDay(q['today'] as String));
        expect([for (final s in due) s.conceptId], q['expect']);
      });
    }

    test('gives the same result every time and leaves its input alone', () {
      final events = [ev('e1', '2027-01-10'), ev('e2', '2027-01-11', item: 'q-2'), ev('e3', '2027-01-15', verdict: 'incorrect')];
      final before = [for (final e in events) {...e}];
      final first = replaySg(events);
      final second = replaySg(events);
      expect(stateJson(first), stateJson(second));
      expect(events, before);
    });

    test('a correction replaces the event it corrects and changes the outcome', () {
      final plain = [ev('e1', '2027-01-10'), ev('e2', '2027-01-11', item: 'q-2')];
      expect(stateJson(replaySg(plain)), containsPair('rung', 1));
      expect(stateJson(replaySg(plain)), containsPair('lapses', 0));

      // e2 was marked wrongly: the correction says incorrect. The correction's own time is later and
      // must not move the evidence to another day.
      final corrected = [...plain, ev('c1', '2027-02-01', item: 'q-2', verdict: 'incorrect', correctionOf: 'e2')];
      final s = stateJson(replaySg(corrected));
      expect(s['rung'], 0);
      expect(s['lapses'], 1);
      expect(s['level'], 'emerging');
      expect(s['last_evidence'], '2027-01-11');
      expect(s['due'], '2027-01-12');
    });

    test('recomputes from scratch: the corrected stream equals a stream that never had the mistake', () {
      final mistaken = [
        ev('e1', '2027-01-10'),
        ev('e2', '2027-01-11', item: 'q-2', verdict: 'incorrect'),
        ev('e3', '2027-01-13', item: 'q-3'),
        ev('c1', '2027-02-01', item: 'q-2', verdict: 'correct', correctionOf: 'e2'),
      ];
      final neverMistaken = [ev('e1', '2027-01-10'), ev('e2', '2027-01-11', item: 'q-2'), ev('e3', '2027-01-13', item: 'q-3')];
      expect(stateJson(replaySg(mistaken)), stateJson(replaySg(neverMistaken)));
      expect(stateJson(replaySg(mistaken))['lapses'], 0);
    });

    test('a correction of a correction replaces the original again; the latest wins', () {
      final events = [
        ev('e1', '2027-01-10'),
        ev('c1', '2027-01-20', verdict: 'incorrect', correctionOf: 'e1'),
        ev('c2', '2027-01-21', verdict: 'correct', correctionOf: 'c1'),
      ];
      expect(stateJson(replaySg(events)), stateJson(replaySg([ev('e1', '2027-01-10')])));
    });

    test('a correction naming an unknown event is ignored', () {
      final events = [ev('e1', '2027-01-10'), ev('c1', '2027-01-11', verdict: 'incorrect', correctionOf: 'nope')];
      expect(stateJson(replaySg(events)), stateJson(replaySg([ev('e1', '2027-01-10')])));
    });

    test('assisted evidence never climbs the ladder', () {
      final assisted = [for (var d = 10; d < 20; d++) ev('a$d', '2027-01-$d', type: 'transfer', independent: false)];
      final s = stateJson(replaySg(assisted));
      expect(s['rung'], -1);
      expect(s['level'], 'emerging');
      expect(s['due'], '2027-01-20');

      // After a real independent success it holds the rung and never raises it.
      final after = replaySg([ev('i1', '2027-01-10', type: 'procedural'), ...assisted.skip(1)]);
      expect(stateJson(after)['rung'], 0);
    });

    test('correcting an independent success to assisted takes the climb back', () {
      final events = [
        ev('e1', '2027-01-10', type: 'procedural'),
        ev('e2', '2027-01-11'),
        ev('c1', '2027-02-01', independent: false, correctionOf: 'e2'),
      ];
      expect(stateJson(replaySg(events))['rung'], 0);
      expect(stateJson(replaySg(events.take(2)))['rung'], 1);
    });
  });

  group('review queue controller', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('review'));
    tearDown(() => tmp.deleteSync(recursive: true));

    final base = ((loadFixtures('verdict').firstWhere((f) => f['name'] == 'ok_with_verdict')['doc'] as Map)['verdict'] as Map)
        .cast<String, dynamic>();
    Map<String, dynamic> verdict(String c, {String item = 'q-1', bool independent = true, String type = 'retrieval'}) => {
          ...base,
          'concept_id': c,
          'item_id': item,
          'assessment_type': type,
          'independent': independent,
          'assistance_count': independent ? 0 : 2,
          'verdict': 'correct',
        };

    ReviewQueueController open(DateTime now, {Map<String, List<String>> bank = const {}}) => ReviewQueueController(
          store: FileEvidenceStore(tmp),
          directory: tmp,
          itemBank: bank,
          clock: () => now,
          engine: const ReferenceRetentionEngine(Rules(), singaporeLocal),
        );

    test('the due list switches at 08:00 Singapore time', () async {
      // Assisted evidence on Jan 10 (local 09:00): due Jan 11.
      await FileEvidenceStore(tmp).appendFromVerdict(
          {...verdict(concept), 'independent': false, 'assistance_count': 2, 'assessment_type': 'procedural'},
          observedAt: DateTime.utc(2027, 1, 10, 1));
      // 07:59 local on Jan 11 is still review day Jan 10; 08:00 local starts Jan 11.
      final before = open(DateTime.utc(2027, 1, 10, 23, 59));
      await before.load();
      expect(before.today, DateTime.utc(2027, 1, 10));
      expect(before.due, isEmpty);
      final after = open(DateTime.utc(2027, 1, 11, 0, 0));
      await after.load();
      expect(after.today, DateTime.utc(2027, 1, 11));
      expect(after.due.map((s) => s.conceptId), [concept]);
    });

    test('postpone counts from the review day, not the calendar day', () async {
      await FileEvidenceStore(tmp).appendFromVerdict(verdict(concept), observedAt: DateTime.utc(2027, 1, 1, 1));
      // Rung 0: due Jan 2. At 07:59 local on Jan 20 the review day is Jan 19.
      final early = open(DateTime.utc(2027, 1, 19, 23, 59));
      await early.load();
      await early.postpone(concept);
      expect(early.states[concept]!.due, DateTime.utc(2027, 1, 20));
      // At 08:00 local the day has moved on.
      final later = open(DateTime.utc(2027, 1, 20, 0, 0));
      await later.load();
      await later.postpone(concept, days: 2);
      expect(later.states[concept]!.due, DateTime.utc(2027, 1, 22));
    });

    test('due list is capped at the daily cap, oldest due first, ties by concept', () async {
      final store = FileEvidenceStore(tmp);
      // Seven assisted attempts: due the next day. Same day for c1, c4, c7 (due Jan 11), etc.
      final days = {'c7': 10, 'c3': 11, 'c5': 12, 'c1': 10, 'c6': 11, 'c2': 12, 'c4': 10};
      for (final e in days.entries) {
        await store.appendFromVerdict(verdict('math.${e.key}', independent: false, type: 'procedural'),
            observedAt: DateTime.utc(2027, 1, e.value, 8));
      }
      final c = open(DateTime.utc(2027, 1, 20, 7));
      await c.load();
      expect(c.states, hasLength(7));
      expect([for (final s in c.due) s.conceptId], ['math.c1', 'math.c4', 'math.c7', 'math.c3', 'math.c6']);

      // Nothing is due before the first due date.
      final early = open(DateTime.utc(2027, 1, 10, 23));
      await early.load();
      expect(early.due, isEmpty);
    });

    test('postpone moves only the due date and survives reopening', () async {
      final store = FileEvidenceStore(tmp);
      await store.appendFromVerdict(verdict(concept, item: 'rb-001', type: 'procedural'), observedAt: DateTime.utc(2027, 1, 10, 8));
      await store.appendFromVerdict(verdict(concept, item: 'rb-002'), observedAt: DateTime.utc(2027, 1, 11, 8));
      final evidenceBefore = File('${tmp.path}/evidence.jsonl').readAsStringSync();

      final now = DateTime.utc(2027, 1, 14, 8);
      final c = open(now);
      await c.load();
      final before = c.states[concept]!;
      expect(c.due.map((s) => s.conceptId), [concept]);

      expect(await c.postpone(concept), isTrue);
      final after = c.states[concept]!;
      expect(after.due, DateTime.utc(2027, 1, 15));
      expect([after.rung, after.lapses, after.level, after.recentItems, after.lastEvidence],
          [before.rung, before.lapses, before.level, before.recentItems, before.lastEvidence]);
      expect(c.due, isEmpty);

      // Evidence is never written by a postponement.
      expect(File('${tmp.path}/evidence.jsonl').readAsStringSync(), evidenceBefore);

      // A new controller on the same directory sees the same postponed state, and the day after it
      // is due again.
      final reopened = open(now);
      await reopened.load();
      expect(reopened.states[concept]!.toJson(), after.toJson());
      expect(reopened.due, isEmpty);
      final tomorrow = open(DateTime.utc(2027, 1, 15, 8));
      await tomorrow.load();
      expect(tomorrow.due.map((s) => s.conceptId), [concept]);
    });

    test('postponing twice keeps going from the postponed date', () async {
      await FileEvidenceStore(tmp).appendFromVerdict(verdict(concept), observedAt: DateTime.utc(2027, 1, 10, 8));
      final c = open(DateTime.utc(2027, 1, 12, 8));
      await c.load();
      await c.postpone(concept); // due was Jan 11 -> Jan 13
      await c.postpone(concept); // Jan 13 is after today -> Jan 14
      final reopened = open(DateTime.utc(2027, 1, 12, 8));
      await reopened.load();
      expect(reopened.states[concept]!.due, DateTime.utc(2027, 1, 14));
    });

    test('new evidence after a postponement supersedes it', () async {
      final store = FileEvidenceStore(tmp);
      await store.appendFromVerdict(verdict(concept), observedAt: DateTime.utc(2027, 1, 10, 8));
      final c = open(DateTime.utc(2027, 1, 12, 8));
      await c.load();
      await c.postpone(concept);
      await store.appendFromVerdict(verdict(concept, item: 'rb-002'), observedAt: DateTime.utc(2027, 1, 12, 9));
      await c.load();
      // Reviewed on Jan 12 at rung 1: due Jan 15, not the postponed date.
      expect(c.states[concept]!.due, DateTime.utc(2027, 1, 15));
    });

    test('a correction written later changes the loaded queue', () async {
      final store = FileEvidenceStore(tmp, clock: () => DateTime.utc(2027, 2, 1));
      final first = await store.appendFromVerdict(verdict(concept), observedAt: DateTime.utc(2027, 1, 10, 8));
      final c = open(DateTime.utc(2027, 1, 12, 8));
      await c.load();
      expect(c.states[concept]!.lapses, 0);
      await store.appendCorrection(first['event_id'] as String, {...verdict(concept), 'verdict': 'incorrect'});
      await c.load();
      expect(c.states[concept]!.lapses, 1);
      expect(c.states[concept]!.due, DateTime.utc(2027, 1, 11));
    });

    test('picks a fresh item per concept, avoiding the recent ones', () async {
      final store = FileEvidenceStore(tmp);
      await store.appendFromVerdict(verdict(concept, item: 'rb-001'), observedAt: DateTime.utc(2027, 1, 10, 8));
      await store.appendFromVerdict(verdict(concept, item: 'rb-002'), observedAt: DateTime.utc(2027, 1, 11, 8));
      final c = open(DateTime.utc(2027, 1, 20), bank: {
        concept: ['rb-001', 'rb-002', 'rb-003', 'rb-004']
      });
      await c.load();
      expect(c.itemFor(concept), 'rb-003');
      expect(c.itemFor('math.unknown'), isNull);

      final allRecent = open(DateTime.utc(2027, 1, 20), bank: {
        concept: ['rb-001', 'rb-002']
      });
      await allRecent.load();
      expect(allRecent.itemFor(concept), 'rb-001'); // least recently used when none is fresh
      expect(open(DateTime.utc(2027, 1, 20)).itemFor(concept), isNull);
    });

    test('postponing an unknown concept does nothing', () async {
      final c = open(DateTime.utc(2027, 1, 12));
      await c.load();
      expect(await c.postpone('math.nope'), isFalse);
      expect(File('${tmp.path}/postponements.jsonl').existsSync(), isFalse);
    });

    test('eraseAll removes evidence and postponements', () async {
      await FileEvidenceStore(tmp).appendFromVerdict(verdict(concept), observedAt: DateTime.utc(2027, 1, 10, 8));
      final c = open(DateTime.utc(2027, 1, 12, 8));
      await c.load();
      await c.postpone(concept);
      await c.eraseAll();
      expect(c.states, isEmpty);
      expect(tmp.listSync(), isEmpty);
    });
  });
}
