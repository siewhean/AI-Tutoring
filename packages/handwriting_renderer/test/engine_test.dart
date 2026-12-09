import 'dart:convert';
import 'dart:io';

import 'package:education_protocol/education_protocol.dart';
import 'package:handwriting_renderer/handwriting_renderer.dart';
import 'package:test/test.dart';
import 'package:universal_ink/universal_ink.dart';

import 'golden_cases.dart';

void expectInside(LaidOutCard card, Bounds r) {
  for (final s in card.strokes) {
    for (final p in s) {
      expect(p.x >= r.x0 && p.x <= r.x1 && p.y >= r.y0 && p.y <= r.y1, isTrue,
          reason: '$p outside ${r.x0},${r.y0},${r.x1},${r.y1} for "${card.caption}"');
    }
  }
  expect(card.bounds.x0 >= r.x0 && card.bounds.x1 <= r.x1 && card.bounds.y0 >= r.y0 && card.bounds.y1 <= r.y1,
      isTrue);
}

/// Every pack slot's text with sample params, as the server could send it.
List<String> packTexts() {
  final pack = jsonDecode(File('../../content/packs/algebra-linear-v1/pack.json').readAsStringSync()) as Map;
  final out = <String>[];
  for (final card in (pack['cards'] as Map).values) {
    for (final slot in ((card as Map)['slots'] as Map).values) {
      for (final sample in const [
        {'int': '3', 'var': 'x', 'position': '2'},
        {'int': '-105', 'var': 'y', 'position': '12'},
      ]) {
        final params = ((slot as Map)['params'] as Map).cast<String, String>();
        var t = slot['text'] as String;
        params.forEach((k, type) => t = t.replaceAll('{$k}', sample[type]!));
        out.add(t);
      }
    }
  }
  return out;
}

String Function(String) ids() {
  var n = 0;
  return (p) => '$p-ai-${++n}';
}

void main() {
  final e = AiWritingEngine();

  group('golden', () {
    for (final c in goldenCases) {
      test('${c.name} matches test/goldens and is deterministic', () {
        final want = File('test/goldens/${c.name}.json').readAsStringSync();
        expect(encodeGolden(c.build(e)), want, reason: 'run dart run tool/make_goldens.dart only for a deliberate change');
        expect(encodeGolden(c.build(AiWritingEngine())), want);
      });
    }

    test('2y + 4 = 12 in a 300 by 200 region stays inside it', () {
      const r = Bounds(40, 120, 340, 320);
      final card = e.layoutCard('EQUATION', '2y + 4 = 12', r);
      expect(card.isInk, isTrue);
      expect(card.strokes, isNotEmpty);
      expectInside(card, r);
    });
  });

  group('layout', () {
    test('no point of any pack text falls outside the region, or the card is refused', () {
      final texts = packTexts();
      expect(texts.length, greaterThan(40));
      var laidOut = 0;
      for (final r in const [Bounds(16, 16, 316, 216), Bounds(400, 500, 600, 620), Bounds(0, 0, 768, 300)]) {
        for (final type in const ['EQUATION', 'WRITE']) {
          for (final t in texts) {
            try {
              final card = e.layoutCard(type, t, r);
              expect(card.isInk, isTrue, reason: 'pack text "$t" needs a glyph the atlas lacks');
              expectInside(card, r);
              laidOut++;
            } on LayoutError catch (err) {
              expect(err.code, 'no_fit');
            }
          }
        }
      }
      expect(laidOut, greaterThan(texts.length * 4));
    });

    test('long text wraps and shrinks before it is refused', () {
      const r = Bounds(0, 0, 300, 200);
      const note = 'An equation is a balance. Undo the steps in reverse order, and do each one to both sides so it '
          'stays level.';
      final card = e.layoutCard('WRITE', note, r);
      expectInside(card, r);
      expect(card.bounds.height, greaterThan(40)); // more than one line
      expect(() => e.layoutCard('WRITE', note, const Bounds(0, 0, 120, 40)),
          throwsA(isA<LayoutError>().having((x) => x.code, 'code', 'no_fit')));
    });

    test('a second card starts below the first and they do not overlap', () {
      const r = Bounds(40, 120, 340, 320);
      final eq = e.layoutCard('EQUATION', '2y + 4 = 12', r);
      final scale = e.layoutTemplate('balance_scale', {'a': 2, 'b': 4, 'c': 12, 'v': 'y'}, r,
          caption: 'c', top: eq.bounds.y1);
      expect(scale.bounds.y0, greaterThanOrEqualTo(eq.bounds.y1));
      for (final s in scale.strokes) {
        for (final p in s) {
          expect(p.y, greaterThan(eq.bounds.y1));
        }
      }
      expectInside(scale, r);
    });

    test('an unsupported character makes the card typeset, and it commits nothing', () {
      final card = e.layoutCard('WRITE', 'Find the value of √9', const Bounds(0, 0, 300, 200));
      expect(card.form, CardForm.typeset);
      expect(card.strokes, isEmpty);
      expect(card.typesetText, isNotNull);
      expect(e.commit(card, pageId: 'p', nextSeq: 1, newId: ids()), isEmpty);
    });

    test('a region too small to write in is refused', () {
      expect(() => e.layoutCard('EQUATION', '2y + 4 = 12', const Bounds(0, 0, 10, 10)),
          throwsA(isA<LayoutError>().having((x) => x.code, 'code', 'empty_region')));
    });
  });

  group('templates', () {
    test('balance_scale and number_line stay inside regions of many sizes', () {
      for (final r in const [
        Bounds(0, 0, 300, 200),
        Bounds(100, 100, 260, 220),
        Bounds(0, 0, 768, 600),
        Bounds(10, 900, 758, 1024),
      ]) {
        for (final t in Templates.supported) {
          try {
            final card = e.layoutTemplate(t, {'a': 3, 'b': -5, 'c': 16, 'v': 'x'}, r, caption: 'c');
            expectInside(card, r);
          } on LayoutError catch (err) {
            expect(err.code, 'no_fit');
          }
        }
      }
    });

    test('balance_scale labels the pans with the card params', () {
      final card = e.layoutTemplate('balance_scale', {'a': 3, 'b': 5, 'c': 20, 'v': 'x'}, const Bounds(0, 0, 300, 200),
          caption: 'Both pans of the balance hold the same amount.');
      expect(card.accessibilityText, contains('3x + 5'));
      expect(card.accessibilityText, contains('20'));
      expect(card.caption, 'Both pans of the balance hold the same amount.');
    });

    test('balance_scale renders step 2 and final balance stages inside region', () {
      const r = Bounds(0, 0, 320, 220);
      final step2 = e.layoutTemplate('balance_scale', {'a': 2, 'b': 4, 'd': 8, 'v': 'y'}, r, caption: 'step 2');
      expectInside(step2, r);
      expect(step2.accessibilityText, contains('- 4'));
      expect(step2.accessibilityText, contains('Left pan: 2y'));
      expect(step2.accessibilityText, contains('Right pan: 8'));

      final step3 = e.layoutTemplate('balance_scale', {'a': 2, 's': 4, 'v': 'y'}, r, caption: 'step 3');
      expectInside(step3, r);
      expect(step3.accessibilityText, contains('÷ 2'));
      expect(step3.accessibilityText, contains('Left pan: y'));
      expect(step3.accessibilityText, contains('Right pan: 4'));
    });

    test('number_line covers 0 and every param', () {
      final card = e.layoutTemplate('number_line', {'a': -7, 'b': 25}, const Bounds(0, 0, 400, 150), caption: '');
      expect(card.accessibilityText, 'Number line from -8 to 26, marked at -7, 25.');
    });

    test('unknown templates and missing params are refused', () {
      const r = Bounds(0, 0, 300, 200);
      expect(() => e.layoutTemplate('pie_chart', {}, r, caption: ''),
          throwsA(isA<LayoutError>().having((x) => x.code, 'code', 'unsupported_template')));
      expect(() => e.layoutTemplate('balance_scale', {'a': 2, 'v': 'y'}, r, caption: ''),
          throwsA(isA<LayoutError>().having((x) => x.code, 'code', 'template_params')));
      expect(() => e.layoutTemplate('number_line', {'v': 'y'}, r, caption: ''),
          throwsA(isA<LayoutError>().having((x) => x.code, 'code', 'template_params')));
    });
  });

  group('one clock for ink and cursor', () {
    final card = e.layoutCard('EQUATION', '2y + 4 = 12', const Bounds(40, 120, 340, 320));
    final tl = e.play(card, durationMs: 2400);

    test('point times rise from 0 to the duration', () {
      var last = 0;
      for (final s in tl.pointTimes) {
        for (final t in s) {
          expect(t, greaterThanOrEqualTo(last));
          last = t;
        }
      }
      expect(tl.pointTimes.first.first, 0);
      expect(last, lessThanOrEqualTo(2400));
    });

    test('while the pen is down the cursor is the tip of the ink', () {
      var lastPoints = 0;
      var sawDown = false, sawUp = false;
      for (var t = 0; t < 2400; t += 7) {
        final f = tl.at(t);
        expect(f.done, isFalse);
        expect(f.cursor, isNotNull);
        final points = f.ink.fold<int>(0, (n, s) => n + s.length);
        expect(points, greaterThanOrEqualTo(lastPoints - 1)); // the partial tip may be replaced by a real point
        lastPoints = points;
        if (f.penDown) {
          sawDown = true;
          expect(f.ink.last.last, f.cursor);
        } else {
          sawUp = true;
        }
      }
      expect(sawDown && sawUp, isTrue);
    });

    test('at the end, and under reduced motion, the whole card shows with no cursor', () {
      for (final f in [tl.at(2400), tl.at(0, reducedMotion: true)]) {
        expect(f.done, isTrue);
        expect(f.cursor, isNull);
        expect(f.ink, card.strokes);
      }
    });
  });

  group('commit', () {
    test('every operation is an ai_teaching add_stroke that PageLog accepts', () {
      final page = PageLog(pageId: 'p1', width: 768, height: 1024);
      // The student wrote first; the AI's ink must leave it alone.
      page.apply(NotebookOp(
        opId: 'op-st-1',
        pageId: 'p1',
        seq: 1,
        author: InkAuthor.student,
        payload: AddStroke(Stroke(
          strokeId: 's-st-1',
          layer: InkLayer.studentInk,
          tool: 'stylus',
          brushVersion: 'pen-1',
          width: 2.5,
          color: '#1C1C1E',
          points: const [InkPoint(60, 60, 0), InkPoint(90, 64, 16)],
        )),
      ));
      const r = Bounds(40, 120, 340, 320);
      final eq = e.layoutCard('EQUATION', '2y + 4 = 12', r);
      final scale = e.layoutTemplate('balance_scale', {'a': 2, 'b': 4, 'c': 12, 'v': 'y'}, r,
          caption: 'c', top: eq.bounds.y1);
      final newId = ids();
      final ops = [
        ...e.commit(eq, pageId: 'p1', nextSeq: page.revision + 1, newId: newId, durationMs: 2400),
      ];
      for (final op in ops) {
        page.apply(op);
      }
      final more = e.commit(scale, pageId: 'p1', nextSeq: page.revision + 1, newId: newId, durationMs: 1800,
          startMs: 2500);
      for (final op in more) {
        page.apply(op);
      }
      ops.addAll(more);
      expect(ops.length, eq.strokes.length + scale.strokes.length);
      expect(page.revision, 1 + ops.length);
      for (final op in ops) {
        expect(op.author, InkAuthor.ai);
        final s = (op.payload as AddStroke).stroke;
        expect(s.layer, InkLayer.aiTeaching);
        validateStroke({
          ...s.toJson(),
          'schema_version': '2.1',
          'document_id': 'd-1',
          'page_id': 'p1',
          'page_size': {'width': 768, 'height': 1024},
          'author': 'ai',
        });
      }
      expect(page.strokes['s-st-1']!.layer, InkLayer.studentInk);
      expect(page.strokes.values.where((s) => s.layer == InkLayer.studentInk), hasLength(1));
    });

    test('an AI stroke on the student layer is refused by the log', () {
      final page = PageLog(pageId: 'p1', width: 768, height: 1024);
      final card = e.layoutCard('EQUATION', '1', const Bounds(0, 0, 300, 200));
      final op = e.commit(card, pageId: 'p1', nextSeq: 1, newId: ids()).single;
      final s = (op.payload as AddStroke).stroke;
      final forged = NotebookOp(
        opId: op.opId,
        pageId: 'p1',
        seq: 1,
        author: InkAuthor.ai,
        payload: AddStroke(Stroke(
          strokeId: s.strokeId,
          layer: InkLayer.studentInk,
          tool: s.tool,
          brushVersion: s.brushVersion,
          width: s.width,
          color: s.color,
          points: s.points,
        )),
      );
      expect(() => page.apply(forged), throwsA(isA<OpError>().having((x) => x.code, 'code', 'layer_author')));
      expect(page.revision, 0);
    });
  });

  test('every pack character has a glyph', () {
    final missing = <String>{};
    for (final t in packTexts()) {
      for (final ch in t.split('')) {
        if (!BuiltInGlyphs.instance.supports(ch)) missing.add(ch);
      }
    }
    expect(missing, isEmpty);
  });

  test('optional maxCap and targetCapHeight scale equations and balance_scale smaller without altering defaults', () {
    const region = Bounds(0, 0, 360, 260);
    final defEq = e.layoutCard('EQUATION', '2y + 4 = 12', region);
    final smallEq = e.layoutCard('EQUATION', '2y + 4 = 12', region, maxCap: 14);
    expect(smallEq.bounds.height, lessThan(defEq.bounds.height));
    expect(smallEq.bounds.width, lessThan(defEq.bounds.width));

    final defScale = e.layoutTemplate('balance_scale', const {'a': 2, 'b': 4, 'c': 12, 'v': 'y'}, region, caption: 'b');
    final smallScale = e.layoutTemplate('balance_scale', const {'a': 2, 'b': 4, 'c': 12, 'v': 'y'}, region,
        caption: 'b', targetCapHeight: 12);
    expect(smallScale.bounds.height, lessThan(defScale.bounds.height));
    expect(smallScale.bounds.width, lessThan(defScale.bounds.width));
  });
}
