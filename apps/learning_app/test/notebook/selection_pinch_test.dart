import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/design/tokens.dart';
import 'package:learning_app/library/notebook_library.dart';
import 'package:learning_app/notebook/lasso.dart';
import 'package:learning_app/notebook/notebook_controller.dart';
import 'package:learning_app/notebook/notebook_document.dart';
import 'package:learning_app/notebook/notebook_screen.dart';
import 'package:universal_ink/universal_ink.dart';

void main() {
  test('two fingers: the middle follows, the gap scales, the line turns', () {
    // Fingers 80 apart, level, end 120 apart, upright: 1.5x and a quarter turn about (250, 300).
    final m =
        Lasso.twoFinger(const Offset(210, 300), const Offset(290, 300), const Offset(250, 240), const Offset(250, 360));
    final p = Lasso.mapPoint(m, const Offset(290, 300));
    expect(p.dx, closeTo(250, 0.01));
    expect(p.dy, closeTo(360, 0.01));
    final still = Lasso.twoFinger(
        const Offset(210, 300), const Offset(290, 300), const Offset(250, 240), const Offset(250, 360),
        turns: false);
    expect(Lasso.mapPoint(still, const Offset(290, 300)).dx, closeTo(310, 0.01), reason: 'scaled, not turned');
    // A photo's frame scales about its middle and stays upright.
    final f = Lasso.mapFrame(Lasso.scaleAbout(Offset.zero, 2), const Rect.fromLTWH(10, 10, 20, 10));
    expect(f, const Rect.fromLTWH(20, 20, 40, 20));
  });

  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('selection_pinch'));
  tearDown(() => tmp.deleteSync(recursive: true));

  testWidgets('pinch and twist a lasso selection with two fingers; one Undo puts it back', (tester) async {
    tester.view.physicalSize = const Size(1024, 1366);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final doc = (await tester.runAsync(() async {
      final store = await NotebookLibraryStore.open(tmp);
      return NotebookDocumentController.open(store, store.notebooks.first);
    }))!;
    addTearDown(() => tester.runAsync(doc.close));
    final c = doc.pages.first;
    // Handwriting-like: pressure varies, so it is not a snapped line with its own handles.
    final pts = [for (var i = 0; i <= 20; i++) InkPoint(200.0 + i * 5, 300, i * 8, pressure: 0.3 + (i % 5) / 20)];
    await tester.runAsync(() => c.commitStroke(pts, tool: 'stylus'));
    await tester.pumpWidget(CupertinoApp(home: NotebookScreen.document(document: doc, title: 'N')));
    await tester.pump();
    c.setTool(Tool.lasso);
    c.select({c.page.strokes.keys.single});
    await tester.pump();

    final r = tester.getRect(find.bySemanticsLabel(RegExp('^Notebook page')).first);
    final k = r.width / Tokens.pageWidth;
    Offset screen(double x, double y) => r.topLeft + Offset(x * k, y * k);

    final a = await tester.startGesture(screen(220, 300), kind: PointerDeviceKind.touch, pointer: 11);
    final b = await tester.startGesture(screen(280, 300), kind: PointerDeviceKind.touch, pointer: 12);
    for (var i = 1; i <= 10; i++) {
      final f = i / 10;
      // From level and 60 apart to upright and 90 apart: 1.5x and a quarter turn.
      await a.moveTo(Offset.lerp(screen(220, 300), screen(250, 255), f)!);
      await b.moveTo(Offset.lerp(screen(280, 300), screen(250, 345), f)!);
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(c.pinchMatrix, isNotNull, reason: 'the selection follows the fingers before they lift');
    final zoomBefore = tester.getRect(find.bySemanticsLabel(RegExp('^Notebook page')).first);
    expect(zoomBefore.width, closeTo(r.width, 0.01), reason: 'the pages did not zoom');

    await tester.runAsync(() async {
      await a.up();
      await b.up();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      await doc.settled;
    });
    await tester.pumpAndSettle();

    final s = c.page.strokes.values.single;
    final box = Lasso.pointBounds([s])!;
    expect(box.width, lessThan(5), reason: 'now upright');
    expect(box.height, closeTo(150, 2), reason: '100 long, 1.5x');
    expect(box.center.dx, closeTo(250, 2));
    expect(box.center.dy, closeTo(300, 2));
    expect(c.pinchMatrix, isNull);

    await tester.runAsync(c.undo);
    await tester.pump();
    final back = Lasso.pointBounds([c.page.strokes.values.single])!;
    expect(back.width, closeTo(100, 0.5));
    expect(back.height, lessThan(1));
  });
}
