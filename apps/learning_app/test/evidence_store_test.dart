import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/learning_progress/evidence_store.dart';

import 'test_support.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('evidence'));
  tearDown(() => tmp.deleteSync(recursive: true));

  final at = DateTime.utc(2026, 12, 7, 4);
  final verdicts = {for (final f in loadFixtures('verdict')) f['name'] as String: f};
  Map<String, dynamic> verdictOf(String name) =>
      ((verdicts[name]!['doc'] as Map)['verdict'] as Map).cast<String, dynamic>();
  List<String> lines() => File('${tmp.path}/evidence.jsonl').existsSync()
      ? File('${tmp.path}/evidence.jsonl').readAsLinesSync()
      : <String>[];

  test('appends an event for each verdict fixture the schema accepts', () async {
    final store = FileEvidenceStore(tmp);
    for (final f in verdicts.values) {
      final verdict = (f['doc'] as Map)['verdict'];
      if (verdict == null) continue; // envelope only: nothing to record
      final v = (verdict as Map).cast<String, dynamic>();
      // answer_field_added is a response-schema failure; the store drops the extra field (next test).
      if (f['name'] == 'answer_field_added') continue;
      if (f['expect'] == 'ok') {
        final e = await store.appendFromVerdict(v, observedAt: at);
        expect(e['independent'], v['independent']);
        expect(e['assistance_count'], v['assistance_count']);
        expect(e['assessment_type'], v['assessment_type']);
        expect(e['correction_of'], isNull);
        expect(e['observed_at'], '2026-12-07T04:00:00.000Z');
      } else {
        await expectLater(store.appendFromVerdict(v, observedAt: at), throwsA(isA<EvidenceRejected>()),
            reason: f['name'] as String);
      }
    }
    expect(lines(), hasLength(1));
  });

  test('the answer text on a verdict is never stored', () async {
    final store = FileEvidenceStore(tmp);
    final e = await store.appendFromVerdict(verdictOf('answer_field_added'), observedAt: at);
    expect(e.containsKey('answer'), isFalse);
    expect(lines().single, isNot(contains('"answer"')));
  });

  test('event ids are unique', () async {
    final store = FileEvidenceStore(tmp);
    final ids = {for (var i = 0; i < 25; i++) (await store.appendFromVerdict(verdictOf('ok_with_verdict'), observedAt: at))['event_id']};
    expect(ids, hasLength(25));
  });

  test('a correction appends a new event naming the earlier one and rewrites nothing', () async {
    final store = FileEvidenceStore(tmp);
    final first = await store.appendFromVerdict(verdictOf('ok_with_verdict'), observedAt: at);
    final before = lines();
    final wrong = {...verdictOf('ok_with_verdict'), 'verdict': 'incorrect'};
    final fix = await store.appendCorrection(first['event_id'] as String, wrong);
    expect(fix['correction_of'], first['event_id']);
    expect(fix['event_id'], isNot(first['event_id']));
    expect(lines().first, before.first);
    expect(lines(), hasLength(2));
    expect([await store.events().length], [2]);
  });

  test('a correction of an unknown event is rejected and writes nothing', () async {
    final store = FileEvidenceStore(tmp);
    await store.appendFromVerdict(verdictOf('ok_with_verdict'), observedAt: at);
    await expectLater(store.appendCorrection('e-0', verdictOf('ok_with_verdict')),
        throwsA(isA<EvidenceRejected>().having((e) => e.code, 'code', 'unknown_correction')));
    expect(lines(), hasLength(1));
  });

  test('events() replays in order and filters by concept', () async {
    final store = FileEvidenceStore(tmp);
    final other = {...verdictOf('ok_with_verdict'), 'concept_id': 'math.other'};
    final a = await store.appendFromVerdict(verdictOf('ok_with_verdict'), observedAt: at);
    final b = await store.appendFromVerdict(other, observedAt: at);
    final c = await store.appendFromVerdict(verdictOf('ok_with_verdict'), observedAt: at);
    expect([for (final e in await store.events().toList()) e['event_id']], [a['event_id'], b['event_id'], c['event_id']]);
    final only = await store.events(conceptId: 'math.other').toList();
    expect([for (final e in only) e['event_id']], [b['event_id']]);
  });

  test('an invalid event is rejected with a typed error and nothing is written', () async {
    final store = FileEvidenceStore(tmp);
    final bad = {...verdictOf('ok_with_verdict')}..remove('verdict_id');
    await expectLater(store.appendFromVerdict(bad, observedAt: at), throwsA(isA<EvidenceRejected>()));
    expect(lines(), isEmpty);
    expect(File('${tmp.path}/evidence.jsonl').existsSync() ? File('${tmp.path}/evidence.jsonl').lengthSync() : 0, 0);
  });

  test('an assisted attempt is never stored as independent', () async {
    final store = FileEvidenceStore(tmp);
    // The server says assisted: independent false is stored as false, never promoted.
    final assisted = {...verdictOf('ok_with_verdict'), 'independent': false, 'assistance_count': 2};
    final e = await store.appendFromVerdict(assisted, observedAt: at);
    expect(e['independent'], isFalse);
    expect(e['assistance_count'], 2);
    // A verdict that claims independent while assisted, or whose assistance came from the UI, is refused.
    await expectLater(store.appendFromVerdict(verdictOf('independent_but_assisted'), observedAt: at), throwsA(isA<EvidenceRejected>()));
    await expectLater(store.appendFromVerdict(verdictOf('ui_assistance_source'), observedAt: at), throwsA(isA<EvidenceRejected>()));
    expect([for (final e in await store.events().toList()) e['independent']], [false]);
  });

  test('events survive reopening the store', () async {
    final first = await FileEvidenceStore(tmp).appendFromVerdict(verdictOf('ok_with_verdict'), observedAt: at);
    final reopened = FileEvidenceStore(tmp);
    expect(await reopened.events().toList(), [first]);
    final next = await reopened.appendFromVerdict(verdictOf('ok_with_verdict'), observedAt: at);
    expect(next['event_id'], isNot(first['event_id']));
    expect(await reopened.events().length, 2);
  });

  test('eraseAll deletes everything and the store keeps working', () async {
    final store = FileEvidenceStore(tmp);
    await store.appendFromVerdict(verdictOf('ok_with_verdict'), observedAt: at);
    await store.eraseAll();
    expect(await store.events().toList(), isEmpty);
    expect(File('${tmp.path}/evidence.jsonl').existsSync(), isFalse);
    await store.eraseAll(); // erasing an empty store is fine
    await store.appendFromVerdict(verdictOf('ok_with_verdict'), observedAt: at);
    expect(await store.events().length, 1);
  });

  test('concurrent appends all land as whole lines', () async {
    final store = FileEvidenceStore(tmp);
    await Future.wait([for (var i = 0; i < 10; i++) store.appendFromVerdict(verdictOf('ok_with_verdict'), observedAt: at)]);
    expect(lines(), hasLength(10));
    for (final l in lines()) {
      jsonDecode(l);
    }
  });
}
