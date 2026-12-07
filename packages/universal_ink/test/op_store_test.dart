import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:universal_ink/universal_ink.dart';

NotebookOp add(int seq, String id, {double y = 100}) => NotebookOp(
      opId: 'op-$seq',
      pageId: 'p1',
      seq: seq,
      author: InkAuthor.student,
      payload: AddStroke(Stroke(
        strokeId: id,
        layer: InkLayer.studentInk,
        tool: 'stylus',
        brushVersion: 'pen-1',
        width: 2.5,
        color: '#1C1C1E',
        points: [InkPoint(40, y, 0), InkPoint(60, y + 10, 16)],
      )),
    );

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('opstore'));
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<OpStore> open(File f) => OpStore.open(f, pageId: 'p1', width: 768, height: 1024);

  test('operations survive close and reopen', () async {
    final f = File('${tmp.path}/p1.jsonl');
    final s = await open(f);
    await s.append(add(1, 's-1'));
    await s.append(add(2, 's-2'));
    await s.close();
    final again = await open(f);
    expect(again.page.revision, 2);
    expect(again.page.strokes.keys, containsAll(['s-1', 's-2']));
    expect(again.recoveredTornBytes, 0);
    await again.close();
  });

  test('a torn last line is cut off and the rest is kept', () async {
    final f = File('${tmp.path}/p1.jsonl');
    final s = await open(f);
    await s.append(add(1, 's-1'));
    await s.close();
    await f.writeAsString('{"schema_version":"2.1","op_id":"op-2"', mode: FileMode.append);
    final again = await open(f);
    expect(again.page.revision, 1);
    expect(again.recoveredTornBytes, greaterThan(0));
    await again.append(add(2, 's-2')); // the file is writable again after recovery
    await again.close();
    expect((await open(f)).page.revision, 2);
  });

  test('a refused operation is never written', () async {
    final f = File('${tmp.path}/p1.jsonl');
    final s = await open(f);
    await s.append(add(1, 's-1'));
    await expectLater(s.append(add(5, 's-2')), throwsA(isA<OpError>()));
    await s.close();
    expect(f.readAsLinesSync(), hasLength(1));
  });

  test('a stored op that breaks a rule is quarantined with everything after it (D21)', () async {
    final f = File('${tmp.path}/p1.jsonl');
    final s = await open(f);
    await s.append(add(1, 's-1'));
    await s.append(add(2, 's-2'));
    await s.close();
    // Written behind the store's back: seq 3 reuses stroke ID s-1, then a valid-looking op 4.
    final bad = jsonEncode(add(3, 's-1').toJson());
    final after = jsonEncode(add(4, 's-4').toJson());
    await f.writeAsString('$bad\n$after\n', mode: FileMode.append);

    final again = await open(f);
    expect(again.page.revision, 2);
    expect(again.quarantinedOps, 2);
    expect(again.quarantineCode, 'duplicate_stroke');
    expect(again.recoveredTornBytes, 0);
    expect(f.readAsLinesSync(), hasLength(2));
    final q = OpStore.quarantineFileFor(f);
    expect(q.path, endsWith('p1.quarantine.jsonl'));
    expect(q.readAsLinesSync(), [bad, after]);
    await again.append(add(3, 's-3')); // the page is usable again
    await again.close();

    final third = await open(f);
    expect(third.page.revision, 3);
    expect(third.quarantinedOps, 0);
    expect(q.readAsLinesSync(), hasLength(2), reason: 'the quarantine is kept');
    await third.close();
  });

  test('a complete line that is not JSON or not an op is quarantined, not dropped silently', () async {
    for (final junk in ['not json at all', '{"op_id": 7}', '[1, 2]']) {
      final f = File('${tmp.path}/p-$junk.jsonl'.replaceAll(RegExp(r'[^A-Za-z0-9/._-]'), '_'));
      final s = await open(f);
      await s.append(add(1, 's-1'));
      await s.close();
      await f.writeAsString('$junk\n${jsonEncode(add(2, 's-2').toJson())}\n', mode: FileMode.append);
      final again = await open(f);
      expect(again.page.revision, 1, reason: junk);
      expect(again.quarantinedOps, 2, reason: junk);
      expect(again.quarantineCode, junk.startsWith('not') ? 'bad_json' : 'bad_op', reason: junk);
      await again.close();
    }
  });

  test('a quarantined tail without a final newline still ends with one', () async {
    final f = File('${tmp.path}/p1.jsonl');
    final s = await open(f);
    await s.append(add(1, 's-1'));
    await s.close();
    await f.writeAsString('${jsonEncode(add(5, 's-5').toJson())}\n{"torn', mode: FileMode.append);
    final again = await open(f);
    expect(again.quarantineCode, 'seq_gap');
    expect(again.quarantinedOps, 2);
    expect(OpStore.quarantineFileFor(f).readAsStringSync(), endsWith('{"torn\n'));
    await again.close();
  });

  test('1,000 strokes replay from disk', () async {
    final f = File('${tmp.path}/p1.jsonl');
    final s = await open(f);
    for (var i = 1; i <= 1000; i++) {
      await s.append(add(i, 's-$i', y: 40.0 + (i % 20) * 45));
    }
    await s.close();
    final sw = Stopwatch()..start();
    final again = await open(f);
    sw.stop();
    expect(again.page.revision, 1000);
    // Not a pass mark: printed so G1 can record the real number on the device.
    print('replayed 1000 strokes in ${sw.elapsedMilliseconds} ms');
    await again.close();
  });
}
