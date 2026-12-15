import 'dart:io';
import 'dart:ui';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/design/tokens.dart';
import 'package:learning_app/notebook/clipboard.dart';
import 'package:learning_app/notebook/highlighter.dart';
import 'package:learning_app/notebook/lasso.dart';
import 'package:learning_app/notebook/notebook_controller.dart';
import 'package:learning_app/notebook/notebook_screen.dart';
import 'package:learning_app/notebook/page_painters.dart';
import 'package:learning_app/notebook/photos.dart';
import 'package:universal_ink/universal_ink.dart';

import 'pictures.dart';
import 'settle.dart';

List<InkPoint> hLine(double x0, double x1, double y) => [
      for (var x = x0; x <= x1; x += 10) InkPoint(x, y, ((x - x0) * 2).round(), pressure: 0.5),
    ];

void main() {
  late Directory tmp;
  late NotebookController a, b;
  late NotebookClipboard clip;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('clip');
    a = await NotebookController.open(File('${tmp.path}/p1.jsonl'));
    b = await NotebookController.open(File('${tmp.path}/p2.jsonl'));
    clip = NotebookClipboard();
    a.clipboard = clip;
    b.clipboard = clip;
  });
  tearDown(() async {
    await a.close();
    await b.close();
    tmp.deleteSync(recursive: true);
  });

  group('copy and paste', () {
    test('nothing picked copies nothing', () async {
      expect(await a.copySelection(), isFalse);
      expect(a.canPaste, isFalse);
      expect(await a.paste(const Offset(100, 100)), isFalse);
    });

    test('ink copied on one page pastes onto another, centred where asked, as one undo', () async {
      await a.commitStroke(hLine(100, 200, 150), tool: 'stylus');
      await a.commitStroke(hLine(100, 200, 190), tool: 'stylus', highlight: true);
      a.setTool(Tool.lasso);
      a.select(a.page.strokes.keys.toSet());
      expect(await a.copySelection(), isTrue);
      expect(b.canPaste, isTrue);

      expect(await b.paste(const Offset(400, 600)), isTrue);
      expect(b.page.strokes, hasLength(2));
      expect(b.tool, Tool.lasso);
      expect(b.selection, b.page.strokes.keys.toSet(), reason: 'the pasted ink is picked, ready to move');
      final box = Lasso.pointBounds(b.selectedStrokes)!;
      expect(box.center.dx, closeTo(400, 0.5));
      expect(box.center.dy, closeTo(600, 0.5));
      expect(b.selectedStrokes.where((s) => s.isHighlight), hasLength(1), reason: 'marks stay highlighter');
      expect(a.page.strokes, hasLength(2), reason: 'the original stays');

      expect(b.undoNote, 'Undo Paste');
      await b.undo();
      expect(b.page.strokes, isEmpty);
    });

    test('a paste by the edge stays on the page', () async {
      await a.commitStroke(hLine(100, 300, 150), tool: 'stylus');
      a.select(a.page.strokes.keys.toSet());
      await a.copySelection();
      await b.paste(const Offset(Tokens.pageWidth, 5));
      final box = Lasso.pointBounds(b.selectedStrokes)!;
      expect(box.right, lessThanOrEqualTo(Tokens.pageWidth + 0.01));
      expect(box.top, greaterThanOrEqualTo(-0.01));
    });

    test('a photo copies with its crop and pastes as a new photo with its own file', () async {
      final ph = await a.insertPhoto(await picture(400, 200));
      await a.putPhoto(a.photos.byId(ph.id)!.copyWith(crop: const Rect.fromLTRB(0.1, 0, 0.9, 1)));
      a.selectPhoto(ph.id);
      expect(await a.copySelection(), isTrue);

      await b.paste(const Offset(300, 300));
      final pasted = b.photos.photos.single;
      expect(pasted.id, isNot(ph.id));
      expect(pasted.crop, const Rect.fromLTRB(0.1, 0, 0.9, 1));
      expect(pasted.frame.center.dx, closeTo(300, 0.5));
      expect(b.selectedPhoto, pasted.id);
      expect(b.photos.pictureFile(pasted)!.existsSync(), isTrue);
      expect(b.photos.image(pasted.id), isNotNull);
    });
  });

  group('on the page', () {
    Future<Offset Function(double, double)> setUpPage(WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(1024, 1366));
      await tester.runAsync(() => a.commitStroke(hLine(100, 200, 150), tool: 'stylus'));
      await tester.pumpWidget(CupertinoApp(home: NotebookScreen(controller: a, title: 'Page 1')));
      a.setTool(Tool.lasso);
      await tester.pump();
      final area = tester.getRect(find.byType(ClipRect).last);
      final t = PageTransform.fit(area.size);
      return (double x, double y) => area.topLeft + t.toScreen(x, y);
    }

    testWidgets('Copy with the Pencil keeps the selection; hold with the lasso to paste', (tester) async {
      final screen = await setUpPage(tester);
      a.select(a.page.strokes.keys.toSet());
      await tester.pump();

      // A Pencil tap on the bar's Copy: the bar takes it, the selection stays.
      final copy = await tester.createGesture(kind: PointerDeviceKind.stylus, pointer: 70);
      await copy.down(tester.getCenter(find.bySemanticsLabel('Copy')));
      await tester.pump();
      await copy.up();
      await tester.pump();
      expect(a.canPaste, isTrue);
      expect(find.bySemanticsLabel('Copied'), findsOneWidget);
      expect(a.selection, hasLength(1));
      await tester.pump(const Duration(seconds: 2));

      // Press and hold on empty paper.
      final hold = await tester.createGesture(kind: PointerDeviceKind.stylus, pointer: 71);
      await hold.down(screen(400, 700));
      await tester.pump(Highlighter.hold + const Duration(milliseconds: 50));
      await hold.up();
      await tester.pump();
      expect(find.text('Paste'), findsOneWidget);
      expect(a.page.strokes, hasLength(1), reason: 'the hold itself draws and pastes nothing');

      // Lifted for real: the paste writes ink, which needs real async.
      final g = await tester.startGesture(tester.getCenter(find.text('Paste')));
      await liftAndSettle(tester, g.up, () => a.page.strokes.length == 2, c: a);
      expect(a.page.strokes, hasLength(2));
      final box = Lasso.pointBounds(a.selectedStrokes)!;
      expect(box.center.dx, closeTo(400, 1));
      expect(box.center.dy, closeTo(700, 1));
      expect(find.text('Paste'), findsNothing);
    });

    testWidgets('a touch elsewhere closes Paste and does nothing else', (tester) async {
      final screen = await setUpPage(tester);
      a.select(a.page.strokes.keys.toSet());
      await a.copySelection();
      a.clearSelection();
      await tester.pump();

      final hold = await tester.createGesture(kind: PointerDeviceKind.stylus, pointer: 72);
      await hold.down(screen(400, 700));
      await tester.pump(Highlighter.hold + const Duration(milliseconds: 50));
      await hold.up();
      await tester.pump();
      expect(find.text('Paste'), findsOneWidget);

      // A Pencil tap on the stroke would pick it; this one only closes Paste.
      final tap = await tester.createGesture(kind: PointerDeviceKind.stylus, pointer: 73);
      await tap.down(screen(150, 150));
      await tap.up();
      await tester.pump();
      expect(find.text('Paste'), findsNothing);
      expect(a.selection, isEmpty);
    });

    testWidgets('a moving lasso never offers Paste', (tester) async {
      final screen = await setUpPage(tester);
      a.select(a.page.strokes.keys.toSet());
      await a.copySelection();
      a.clearSelection();
      await tester.pump();
      final loop = await tester.createGesture(kind: PointerDeviceKind.stylus, pointer: 74);
      await loop.down(screen(400, 700));
      await loop.moveTo(screen(500, 700));
      await tester.pump(Highlighter.hold + const Duration(milliseconds: 50));
      await loop.up();
      await tester.pump();
      expect(find.text('Paste'), findsNothing);
    });

    testWidgets('More offers Paste once something is copied', (tester) async {
      await setUpPage(tester);
      await tester.tap(find.bySemanticsLabel('More'));
      await tester.pumpAndSettle();
      expect(find.text('Paste'), findsNothing);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      a.select(a.page.strokes.keys.toSet());
      await a.copySelection();
      await tester.tap(find.bySemanticsLabel('More'));
      await tester.pumpAndSettle();
      // Lifted for real: the paste writes ink, which needs real async.
      final g = await tester.startGesture(tester.getCenter(find.text('Paste')));
      await liftAndSettle(tester, g.up, () => a.page.strokes.length == 2, c: a);
      expect(a.page.strokes, hasLength(2));
    });
  });

  test('placeAt keeps big things at the page edge', () {
    final r = NotebookClipboard.placeAt(const Rect.fromLTWH(0, 0, 100, 50), const Offset(-20, 2000), 800, 1000);
    expect(r, const Rect.fromLTWH(0, 950, 100, 50));
    expect(PagePhoto.full, const Rect.fromLTRB(0, 0, 1, 1));
  });
}
