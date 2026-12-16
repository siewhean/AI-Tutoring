import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:universal_ink/universal_ink.dart';

NotebookOp addOp(int seq, String id, List<List<double>> pts,
        {InkAuthor author = InkAuthor.student, InkLayer layer = InkLayer.studentInk}) =>
    NotebookOp(
      opId: 'op-$seq',
      pageId: 'p1',
      seq: seq,
      author: author,
      payload: AddStroke(Stroke(
        strokeId: id,
        layer: layer,
        tool: author == InkAuthor.student ? 'stylus' : 'generated',
        brushVersion: 'pen-1',
        width: 2.5,
        color: '#1C1C1E',
        points: [for (var i = 0; i < pts.length; i++) InkPoint(pts[i][0], pts[i][1], 16 * i)],
      )),
    );

SemanticNotebook memoryPage() => SemanticNotebook.memory(pageId: 'p1', width: 768, height: 1024);

/// The D10 page: a1 and a2 share a line, b1 is below.
Future<SemanticNotebook> d10Page([SemanticNotebook? nb]) async {
  final n = nb ?? memoryPage();
  await n.apply(addOp(1, 'a1', [
    [40, 100],
    [52, 114]
  ]));
  await n.apply(addOp(2, 'a2', [
    [100, 100],
    [112, 114]
  ]));
  await n.apply(addOp(3, 'b1', [
    [40, 200],
    [52, 214]
  ]));
  return n;
}

Map<String, List<String>> lineSnapshot(SemanticNotebook n) => {
      for (final o in n.lines.objects.values)
        o.objectId: [...o.strokeIds, o.isLive ? 'live' : 'gone@${o.invalidatedRev}']
    };

void main() {
  group('crop fixtures from tools/reference_ink.py', () {
    final files = Directory('../../contracts/fixtures/crops')
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.json'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));

    test('fixtures are present', () => expect(files, isNotEmpty));

    for (final f in files) {
      final d = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      test('crop scenario ${d['name']}', () async {
        final meta = d['page'] as Map<String, dynamic>;
        final nb = SemanticNotebook.memory(
          pageId: meta['page_id'] as String,
          width: (meta['width'] as num).toDouble(),
          height: (meta['height'] as num).toDouble(),
        );
        for (final op in d['ops'] as List) {
          await nb.apply(NotebookOp.fromJson(op as Map<String, dynamic>));
        }
        final before = lineSnapshot(nb);
        final regions = d['regions'] as List;
        final expected = d['expect'] as List;
        for (var i = 0; i < regions.length; i++) {
          final r = [for (final v in regions[i] as List) (v as num).toDouble()];
          final want = expected[i] as Map<String, dynamic>;
          final region = await nb.setQuestionRegion(Bounds(r[0], r[1], r[2], r[3]));
          final plan = nb.planCrop(questionRegionId: region.objectId);
          expect(plan.labels, Map<String, String>.from(want['labels'] as Map), reason: 'region $i');
          if (want['bounds'] == null) {
            expect(plan.bounds, isNull, reason: 'region $i');
          } else {
            final wb = [for (final v in want['bounds'] as List) (v as num).toDouble()];
            final b = plan.bounds!;
            final got = [b.x0, b.y0, b.width, b.height];
            for (var j = 0; j < 4; j++) {
              expect(got[j], closeTo(wb[j], 0.0006), reason: 'region $i bound $j');
            }
          }
          // Plain planCrop on the index gives the same answer as the notebook.
          expect(planCrop(nb.lines, Bounds(r[0], r[1], r[2], r[3])).labels, plan.labels);
        }
        expect(lineSnapshot(nb), before, reason: 'choosing regions never changes line objects (D10)');
      });
    }
  });

  group('question region (D10)', () {
    test('changing the region keeps every line object and raises the cancel epoch', () async {
      final nb = await d10Page();
      final lines = lineSnapshot(nb);
      expect(nb.lines.liveLines().map((o) => o.strokeIds), [
        ['a1', 'a2'],
        ['b1'],
      ]);
      final rev = nb.revision;
      var epoch = nb.cancelEpoch;
      final seenRegions = <String>{};
      for (final r in const [
        Bounds(0, 0, 768, 1024),
        Bounds(0, 180, 768, 260),
        Bounds(0, 0, 65, 1024),
        Bounds(0, 0, 768, 1024),
      ]) {
        final q = await nb.setQuestionRegion(r);
        expect(seenRegions.add(q.objectId), isTrue, reason: 'a region ID never comes back');
        expect(nb.cancelEpoch, greaterThan(epoch));
        epoch = nb.cancelEpoch;
        expect(nb.revision, rev, reason: 'a region is not an operation');
        expect(lineSnapshot(nb), lines);
        expect(nb.live(kind: SemanticKind.questionRegion).map((o) => o.objectId), [q.objectId]);
      }
      for (final id in seenRegions.take(3)) {
        expect(nb.byId(id)!.isLive, isFalse);
        expect(nb.liveIds(), isNot(contains(id)));
      }
      await nb.clearQuestionRegion();
      expect(nb.cancelEpoch, epoch + 1);
      expect(nb.questionRegion, isNull);
      await nb.clearQuestionRegion();
      expect(nb.cancelEpoch, epoch + 1, reason: 'nothing changed, so no new epoch');
    });

    test('multi-column Y-bands split horizontally so boxing the right column finds its lines', () async {
      final nb = memoryPage();
      await nb.apply(addOp(1, 'l1', [[80, 460], [92, 474]]));
      await nb.apply(addOp(2, 'm1', [[300, 460], [312, 474]]));
      await nb.apply(addOp(3, 'r1a', [[500, 460], [512, 474]]));
      await nb.apply(addOp(4, 'r1b', [[535, 460], [547, 474]]));
      await nb.apply(addOp(5, 'l2', [[80, 495], [92, 509]]));
      await nb.apply(addOp(6, 'm2', [[300, 495], [312, 509]]));
      await nb.apply(addOp(7, 'r2', [[500, 495], [512, 509]]));

      expect(nb.lines.liveLines().map((o) => o.strokeIds), [
        ['l1'],
        ['m1'],
        ['r1a', 'r1b'],
        ['l2'],
        ['m2'],
        ['r2'],
      ]);

      final region = await nb.setQuestionRegion(const Bounds(485, 450, 595, 515));
      final plan = nb.planCrop(questionRegionId: region.objectId);
      expect(plan.labels.keys, ['L1', 'L2']);
      expect((nb.byId(plan.labels['L1']!)! as LineObject).strokeIds, ['r1a', 'r1b']);
      expect((nb.byId(plan.labels['L2']!)! as LineObject).strokeIds, ['r2']);
    });

    test('typed lines join the crop in reading order, and the tutor can name them', () async {
      final nb = memoryPage();
      await nb.apply(addOp(1, 'w1', [[80, 540], [200, 552]])); // handwritten working, below
      nb.textLines = [
        TextLineObject(objectId: 'tb1.0', pageId: 'p1', bounds: const Bounds(80, 500, 260, 520), text: '3x + 7 = 22'),
        TextLineObject(objectId: 'tb2.0', pageId: 'p1', bounds: const Bounds(80, 900, 260, 920), text: 'far away'),
      ];
      final region = await nb.setQuestionRegion(const Bounds(60, 490, 400, 570));
      final plan = nb.planCrop(questionRegionId: region.objectId);
      expect(plan.labels, {'L1': 'tb1.0', 'L2': nb.lines.liveLines().single.objectId});
      expect((nb.byId('tb1.0')! as TextLineObject).text, '3x + 7 = 22');
      expect(nb.liveIds(), containsAll(['tb1.0', 'tb2.0']));
      // The tutor's example space keeps clear of typed lines and blocked areas.
      nb.blocked = [const Bounds(0, 0, 768, 480)];
      final ex = await nb.allocateExampleRegion(minW: 300, minH: 200);
      expect(ex, isNotNull);
      for (final t in nb.textLines) {
        expect(ex!.bounds.y0 >= t.bounds.y1 || ex.bounds.y1 <= t.bounds.y0 || ex.bounds.x0 >= t.bounds.x1, isTrue);
      }
      expect(ex!.bounds.y0, greaterThanOrEqualTo(480));
    });

    test('a crop needs the live question region', () async {
      final nb = await d10Page();
      final old = await nb.setQuestionRegion(const Bounds(0, 0, 768, 1024));
      await nb.setQuestionRegion(const Bounds(0, 180, 768, 260));
      expect(() => nb.planCrop(questionRegionId: old.objectId), throwsStateError);
      expect(() => nb.planCrop(questionRegionId: 'line-p1-r2-0'), throwsStateError);
    });

    test('a region drawn backwards or past the page edge is normalised; an empty one is refused', () async {
      final nb = memoryPage();
      final q = await nb.setQuestionRegion(const Bounds(900, 300, 100, -20));
      expect([q.bounds.x0, q.bounds.y0, q.bounds.x1, q.bounds.y1], [100, 0, 768, 300]);
      expect(() => nb.setQuestionRegion(const Bounds(10, 10, 10, 50)), throwsArgumentError);
      final j = q.toJson();
      expect(j['kind'], 'question_region');
      expect(j['stroke_ids'], isEmpty);
      expect(j['created_rev'], 0);
    });

    test('region objects serialise as semantic-object-2.1', () async {
      final nb = await d10Page();
      final q = await nb.setQuestionRegion(const Bounds(0, 0, 400, 300));
      await nb.clearQuestionRegion();
      final j = q.toJson();
      expect(j.keys.toSet(), {
        'schema_version', 'object_id', 'kind', 'page_id', 'created_rev', 'invalidated_rev', 'bounds', //
        'stroke_ids', 'transcription',
      });
      expect(j['object_id'], matches(RegExp(r'^[A-Za-z0-9._:-]+$')));
      expect(j['invalidated_rev'], 3);
      expect(RegionObject.fromJson(j).toJson(), j);
    });
  });

  group('revisions and IDs', () {
    test('revision is the op seq: it only rises, and undo and redo are new operations', () async {
      final nb = memoryPage();
      final revs = <int>[nb.revision];
      await nb.apply(addOp(1, 's-1', [
        [40, 100],
        [60, 110]
      ]));
      revs.add(nb.revision);
      await nb.apply(
          const NotebookOp(opId: 'op-2', pageId: 'p1', seq: 2, author: InkAuthor.student, payload: Undo('op-1')));
      revs.add(nb.revision);
      expect(nb.page.strokes, isEmpty);
      await nb.apply(
          const NotebookOp(opId: 'op-3', pageId: 'p1', seq: 3, author: InkAuthor.student, payload: Redo('op-2')));
      revs.add(nb.revision);
      expect(nb.page.strokes.keys, ['s-1']);
      expect(revs, [0, 1, 2, 3]);
      await expectLater(
          nb.apply(addOp(3, 's-2', [
            [40, 300],
            [60, 310]
          ])),
          throwsA(isA<OpError>()));
      expect(nb.revision, 3, reason: 'a refused op changes nothing');
      // The line came back after redo with a new ID: the old ones stay invalidated.
      final ids = nb.lines.objects.keys.toList();
      expect(ids.toSet(), hasLength(ids.length));
      expect(nb.lines.liveLines().single.objectId, 'line-p1-r3-0');
    });

    test('across every op fixture an ID never names two stroke lists or comes back', () {
      final files =
          Directory('../../contracts/fixtures/ops').listSync().whereType<File>().where((f) => f.path.endsWith('.json'));
      for (final f in files) {
        final d = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
        final meta = d['page'] as Map<String, dynamic>;
        final page = PageLog(
            pageId: meta['page_id'] as String,
            width: (meta['width'] as num).toDouble(),
            height: (meta['height'] as num).toDouble());
        final index = LineIndex(page.pageId);
        final meaning = <String, String>{};
        final gone = <String>{};
        var lastRev = 0;
        for (final raw in d['ops'] as List) {
          try {
            page.apply(NotebookOp.fromJson(raw as Map<String, dynamic>));
          } on OpError {
            continue;
          }
          index.refresh(page);
          index.refresh(page); // a second refresh at the same revision changes nothing
          expect(page.revision, greaterThan(lastRev));
          lastRev = page.revision;
          for (final o in index.objects.values) {
            final m = o.strokeIds.join(',');
            expect(meaning.putIfAbsent(o.objectId, () => m), m, reason: '${d['name']}: ${o.objectId}');
            if (o.isLive) {
              expect(gone, isNot(contains(o.objectId)), reason: '${d['name']}: ${o.objectId} came back');
            } else {
              gone.add(o.objectId);
            }
          }
        }
      }
    });

    test('region IDs never repeat after closing and reopening the page', () async {
      final tmp = Directory.systemTemp.createTempSync('semantic');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final f = File('${tmp.path}/p1.jsonl');
      Future<SemanticNotebook> open() => SemanticNotebook.open(f, pageId: 'p1', width: 768, height: 1024);

      final nb = await d10Page(await open());
      final q1 = await nb.setQuestionRegion(const Bounds(0, 0, 400, 300));
      final ex = await nb.allocateExampleRegion(minW: 200, minH: 120);
      final q2 = await nb.setQuestionRegion(const Bounds(0, 0, 768, 300));
      await nb.close();

      final again = await open();
      expect(again.revision, 3);
      expect(again.byId(q1.objectId)!.isLive, isFalse);
      expect(again.questionRegion!.objectId, q2.objectId);
      expect(again.byId(ex!.objectId)!.isLive, isTrue);
      final q3 = await again.setQuestionRegion(const Bounds(0, 0, 300, 300));
      expect({q1.objectId, q2.objectId, ex.objectId}, isNot(contains(q3.objectId)));
      expect(again.byId(q2.objectId)!.isLive, isFalse);
      await again.close();

      // A torn last line in the region file is skipped: that object was never handed out.
      await File('${tmp.path}/p1.regions.jsonl').writeAsString('{"event":"cre', mode: FileMode.append);
      final third = await open();
      expect(third.questionRegion!.objectId, q3.objectId);
      await third.close();
    });
  });

  group('example region allocator', () {
    test('never overlaps ink, the question region or another example region', () async {
      final nb = await d10Page();
      await nb.apply(addOp(
          4,
          'ai-1',
          [
            [600, 40],
            [700, 60]
          ],
          author: InkAuthor.ai,
          layer: InkLayer.aiMark));
      final q = await nb.setQuestionRegion(const Bounds(0, 60, 360, 260));
      final epoch = nb.cancelEpoch;
      final taken = <Bounds>[q.bounds, for (final s in nb.page.strokes.values) s.bounds];
      for (var i = 0; i < 4; i++) {
        final ex = await nb.allocateExampleRegion(minW: 300, minH: 160);
        expect(ex, isNotNull);
        final b = ex!.bounds;
        expect(b.width, 300);
        expect(b.height, 160);
        expect(b.x0 >= 0 && b.y0 >= 0 && b.x1 <= 768 && b.y1 <= 1024, isTrue);
        for (final t in taken) {
          final overlap = b.x0 < t.x1 && t.x0 < b.x1 && b.y0 < t.y1 && t.y0 < b.y1;
          expect(overlap, isFalse, reason: '${ex.objectId} overlaps');
        }
        taken.add(b);
        expect(ex.kind, SemanticKind.exampleRegion);
      }
      expect(nb.cancelEpoch, epoch, reason: 'offering an example region does not cancel the turn');
      expect(nb.live(kind: SemanticKind.exampleRegion), hasLength(4));
    });

    test('is deterministic and returns null when the page is full', () async {
      final a = await d10Page();
      final b = await d10Page();
      final ra = await a.allocateExampleRegion(minW: 250, minH: 100);
      final rb = await b.allocateExampleRegion(minW: 250, minH: 100);
      expect([ra!.bounds.x0, ra.bounds.y0], [rb!.bounds.x0, rb.bounds.y0]);
      expect(ra.objectId, rb.objectId);
      expect(await a.allocateExampleRegion(minW: 760, minH: 100), isNull);
      final before = a.liveIds();
      await a.releaseExampleRegion(ra.objectId);
      expect(a.liveIds(), before.difference({ra.objectId}));
      expect(() => a.releaseExampleRegion('line-p1-r1-0'), throwsArgumentError);
    });
  });

  group('crop renderer', () {
    Future<(SemanticNotebook, CropPlan)> page() async {
      final nb = await d10Page();
      await nb.apply(addOp(4, 'far', [
        [500, 700],
        [560, 720]
      ])); // student work outside the region
      await nb.apply(addOp(
          5,
          'ai-1',
          [
            [60, 150],
            [200, 150]
          ],
          author: InkAuthor.ai,
          layer: InkLayer.aiMark));
      final q = await nb.setQuestionRegion(const Bounds(0, 0, 400, 300));
      return (nb, nb.planCrop(questionRegionId: q.objectId));
    }

    test('writes a valid, deterministic PNG of the labelled lines only', () async {
      final (nb, plan) = await page();
      expect(plan.labels.keys, ['L1', 'L2']);
      final r = CropRenderer(nb);
      final png = await r.renderPng(plan, marginLabels: false);
      expect(png.sublist(0, 8), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
      final img = r.rasterize(plan, marginLabels: false);
      expect(png.buffer.asByteData().getUint32(16), img.width);
      expect(png.buffer.asByteData().getUint32(20), img.height);
      expect(await r.renderPng(plan, marginLabels: false), png);

      // Paper + ink only, ink near a1's start, nothing where the AI mark crosses the gap.
      int sample(double x, double y) =>
          img.at((8 + (x - plan.bounds!.x0) * plan.scale).round(), (8 + (y - plan.bounds!.y0) * plan.scale).round());
      expect(sample(41, 101), 0);
      expect(sample(150, 150), 255, reason: 'the AI mark is not student ink');
      // The far stroke is outside the crop bounds, so the image is just the two lines.
      expect(img.height, 16 + ((214 - 100) * plan.scale).ceil());
    });

    test('margin labels widen the image and draw beside each line', () async {
      final (nb, plan) = await page();
      final r = CropRenderer(nb);
      final plain = r.rasterize(plan, marginLabels: false);
      final labelled = r.rasterize(plan, marginLabels: true);
      expect(labelled.width, plain.width + 36);
      var dark = 0;
      for (var y = 0; y < labelled.height; y++) {
        for (var x = 0; x < 8 + 36; x++) {
          if (labelled.at(x, y) == 0) dark++;
        }
      }
      expect(dark, greaterThan(0));
    });

    test('refuses a plan whose lines changed since it was made', () async {
      final (nb, plan) = await page();
      await nb.apply(const NotebookOp(
          opId: 'op-6', pageId: 'p1', seq: 6, author: InkAuthor.student, payload: EraseStrokes(['b1'])));
      expect(() => CropRenderer(nb).rasterize(plan, marginLabels: true), throwsStateError);
      expect(() => CropRenderer(nb).rasterize(const CropPlan({}, null, 2), marginLabels: false), throwsStateError);
    });

    test('a very large crop is scaled down to the pixel cap', () {
      final index = LineIndex('p1');
      final page = PageLog(pageId: 'p1', width: 4000, height: 4000)
        ..apply(addOp(1, 's-1', [
          [0, 10],
          [3000, 20]
        ]));
      index.refresh(page);
      final plan = planCrop(index, const Bounds(0, 0, 4000, 4000));
      expect(plan.scale * plan.bounds!.width, closeTo(2048, 0.001));
    });
  });

  group('near-box example region placement', () {
    test('places free rect beside or near the question box instead of top-left corner', () async {
      final nb = memoryPage();
      // Student wrote an equation near the bottom-right at x=480..620, y=520..580.
      await nb.apply(addOp(1, 'q1', [
        [485, 525],
        [615, 575],
      ]));
      final q = await nb.setQuestionRegion(const Bounds(480, 520, 620, 580));

      final ex = await nb.allocateExampleRegion(minW: 360, minH: 260, near: q.bounds);
      expect(ex, isNotNull);
      final b = ex!.bounds;
      // Should sit near y=520 (to the left of the box at x <= 464) rather than y=16 at the top-left.
      expect(b.y0, greaterThanOrEqualTo(350));
      expect(b.x1, lessThanOrEqualTo(q.bounds.x0 - 16 + 0.001));
    });

    test('never overlaps existing student strokes when placing near target', () async {
      final nb = memoryPage();
      await nb.apply(addOp(1, 's-left', [
        [80, 460],
        [360, 520],
      ]));
      await nb.apply(addOp(2, 's-right', [
        [485, 460],
        [590, 510],
      ]));
      final q = await nb.setQuestionRegion(const Bounds(480, 455, 595, 515));
      final ex = await nb.allocateExampleRegion(minW: 360, minH: 260, near: q.bounds);
      expect(ex, isNotNull);
      for (final s in nb.page.strokes.values) {
        final sb = s.bounds;
        final overlaps = ex!.bounds.x0 < sb.x1 + 16 &&
            sb.x0 - 16 < ex.bounds.x1 &&
            ex.bounds.y0 < sb.y1 + 16 &&
            sb.y0 - 16 < ex.bounds.y1;
        expect(overlaps, isFalse);
      }
    });
  });

  group('highlighter isolation', () {
    test('highlighter strokes are excluded from groupLines and CropRenderer', () async {
      final nb = await d10Page();
      final beforeLines = lineSnapshot(nb);
      await nb.apply(NotebookOp(
        opId: 'op-hl-1',
        pageId: 'p1',
        seq: 4,
        author: InkAuthor.student,
        payload: AddStroke(Stroke(
          strokeId: 'hl-1',
          layer: InkLayer.studentInk,
          tool: 'stylus',
          brushVersion: 'highlighter-1',
          width: 18.0,
          color: '#FFE042',
          points: const [InkPoint(35, 105, 0), InkPoint(130, 105, 16)],
        )),
      ));
      expect(nb.page.strokes['hl-1']!.isHighlight, isTrue);
      expect(nb.lines.liveLines().map((o) => o.strokeIds), [
        ['a1', 'a2'],
        ['b1'],
      ]);
      // Existing line IDs and stroke lists remain untouched.
      expect(lineSnapshot(nb), beforeLines);

      final q = await nb.setQuestionRegion(const Bounds(0, 0, 400, 300));
      final plan = nb.planCrop(questionRegionId: q.objectId);
      final img = CropRenderer(nb).rasterize(plan, marginLabels: false);
      // Point along hl-1 between a1 (40..52) and a2 (100..112) must remain pure paper (255).
      final midX = (8 + (75 - plan.bounds!.x0) * plan.scale).round();
      final midY = (8 + (105 - plan.bounds!.y0) * plan.scale).round();
      expect(img.at(midX, midY), 255);
    });
  });
}
