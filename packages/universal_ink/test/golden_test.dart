import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:universal_ink/universal_ink.dart';

/// Replays contracts/fixtures/ops/*.json (written by tools/make_ops_fixtures.py
/// from the Python reference) and requires identical results.
void main() {
  final dir = Directory('../../contracts/fixtures/ops');
  final files = dir.listSync().whereType<File>().where((f) => f.path.endsWith('.json')).toList()
    ..sort((a, b) => a.path.compareTo(b.path));

  test('fixtures are present', () => expect(files, hasLength(7)));

  for (final f in files) {
    final d = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
    test('golden scenario ${d['name']}', () {
      final meta = d['page'] as Map<String, dynamic>;
      final page = PageLog(
        pageId: meta['page_id'] as String,
        width: (meta['width'] as num).toDouble(),
        height: (meta['height'] as num).toDouble(),
      );
      final index = LineIndex(page.pageId);
      final ops = d['ops'] as List;
      final expected = d['expect'] as List;
      for (var i = 0; i < ops.length; i++) {
        final want = expected[i] as Map<String, dynamic>;
        final op = NotebookOp.fromJson(ops[i] as Map<String, dynamic>);
        if (want.containsKey('error')) {
          final revBefore = page.revision;
          expect(() => page.apply(op), throwsA(isA<OpError>().having((e) => e.code, 'code', want['error'])),
              reason: 'op ${op.opId}');
          expect(page.revision, revBefore, reason: 'a refused op must not change the page');
          continue;
        }
        page.apply(op);
        index.refresh(page);
        expect(page.revision, want['revision'], reason: 'op ${op.opId}');
        expect(page.strokes.keys.toList()..sort(), want['live_strokes'], reason: 'op ${op.opId}');
        final lines = index.liveLines();
        final wantLines = want['lines'] as List;
        expect(lines.length, wantLines.length, reason: 'op ${op.opId}');
        for (var k = 0; k < lines.length; k++) {
          final w = wantLines[k] as Map<String, dynamic>;
          expect(lines[k].objectId, w['object_id'], reason: 'op ${op.opId}');
          expect(lines[k].strokeIds, w['stroke_ids'], reason: 'op ${op.opId}');
          final wb = [for (final v in w['bounds'] as List) (v as num).toDouble()];
          final b = lines[k].bounds;
          final got = [b.x0, b.y0, b.width, b.height];
          for (var j = 0; j < 4; j++) {
            expect(got[j], closeTo(wb[j], 0.0006), reason: 'op ${op.opId} bound $j');
          }
        }
        final invalidated = [for (final o in index.objects.values) if (!o.isLive) o.objectId]..sort();
        expect(invalidated, want['invalidated'], reason: 'op ${op.opId}');
      }
    });
  }
}
