import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/library/notebook_library.dart';
import 'package:learning_app/notebook/notebook_document.dart';
import 'package:learning_app/notebook/notebook_screen.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('page_two'));
  tearDown(() => tmp.deleteSync(recursive: true));

  testWidgets('the pen writes on page 2, below the first screenful (15 Dec iPad bug)', (tester) async {
    tester.view.physicalSize = const Size(1024, 768);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final doc = (await tester.runAsync(() async {
      final store = await NotebookLibraryStore.open(tmp);
      return NotebookDocumentController.open(store, store.notebooks.first);
    }))!;
    addTearDown(() => tester.runAsync(doc.close));
    await tester.pumpWidget(CupertinoApp(home: NotebookScreen.document(document: doc, title: 'N')));
    await tester.pump();

    Future<void> stroke(Offset a) async {
      await tester.runAsync(() async {
        final g = await tester.startGesture(a, kind: PointerDeviceKind.stylus);
        for (var i = 1; i <= 6; i++) {
          await g.moveTo(a + Offset(12.0 * i, 4.0 * i));
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        await g.up();
        await Future<void>.delayed(const Duration(milliseconds: 80));
        await doc.settled;
      });
      await tester.pumpAndSettle();
    }

    await stroke(const Offset(450, 300));
    expect(doc.pages[0].page.strokes, hasLength(1));
    expect(doc.pageCount, 2, reason: 'a blank page waits below');

    await tester.tap(find.bySemanticsLabel('Next page'));
    await tester.pumpAndSettle();
    expect(doc.activePageIndex, 1);
    final r = tester.getRect(find.bySemanticsLabel(RegExp('^Notebook page')).at(1));
    await stroke(Offset(r.left + 200, (r.top + 200).clamp(150, 700)));
    expect(doc.pages[1].page.strokes, hasLength(1));
    expect(doc.pages[0].page.strokes, hasLength(1), reason: 'nothing lands on page 1 instead');
    expect(doc.pageCount, 3, reason: 'a new blank page waits below page 2');

    await stroke(Offset(r.left + 200, (r.top + 300).clamp(150, 700)));
    expect(doc.pages[1].page.strokes, hasLength(2));
  });
}
