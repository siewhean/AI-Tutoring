import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/library/notebook_library.dart';
import 'package:learning_app/notebook/notebook_document.dart';
import 'package:learning_app/notebook/page_manager.dart';
import 'package:learning_app/notebook/paper.dart';
import 'package:universal_ink/universal_ink.dart';

List<InkPoint> line(double y) => [for (var x = 100.0; x <= 200; x += 10) InkPoint(x, y, x.round(), pressure: 0.5)];

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('pages'));
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<NotebookDocumentController> threePages() async {
    final store = await NotebookLibraryStore.open(tmp);
    final doc = await NotebookDocumentController.open(store, store.notebooks.first);
    await doc.addPage();
    await doc.addPage();
    for (var i = 0; i < 3; i++) {
      await doc.pages[i].commitStroke(line(100.0 + i * 100), tool: 'stylus');
    }
    await doc.settled;
    expect(doc.pageCount, 4, reason: 'writing on the last page puts a blank page below it');
    expect(doc.pages.last.hasContent, isFalse);
    expect(doc.pagesForExport, hasLength(3));
    doc.setActivePage(0);
    return doc;
  }

  double firstY(NotebookDocumentController doc, int i) => doc.pages[i].page.strokes.values.first.points.first.y;

  test('delete keeps the ink on disk; undo puts the page back where it was', () async {
    final doc = await threePages();
    final deleted = await doc.deletePage(1);
    expect(doc.pageCount, 3);
    expect([firstY(doc, 0), firstY(doc, 1)], [100, 300]);
    final kept = Directory('${tmp.path}/notebooks/nb-default')
        .listSync()
        .map((e) => e.uri.pathSegments.last)
        .where((n) => n.contains('deleted') && n.endsWith('p2.jsonl'));
    expect(kept, hasLength(1), reason: 'the ink is set aside, not destroyed');

    // A new page never reuses the deleted page's id.
    final added = await doc.addPage();
    expect(added.page.pageId, 'p5');
    await doc.deletePage(3);

    await doc.restorePage(deleted);
    expect(doc.pageCount, 4);
    expect([firstY(doc, 0), firstY(doc, 1), firstY(doc, 2)], [100, 200, 300]);
    expect(doc.activePageIndex, 1);
    await doc.close();

    final reopened = await NotebookLibraryStore.open(tmp);
    expect(reopened.notebooks.first.pageIds, ['p1', 'p2', 'p3', 'p4']);
  });

  test('the only page cannot be deleted', () async {
    final store = await NotebookLibraryStore.open(tmp);
    final doc = await NotebookDocumentController.open(store, store.notebooks.first);
    expect(() => doc.deletePage(0), throwsStateError);
    expect(doc.pageCount, 1);
    await doc.close();
  });

  test('duplicate copies the ink and paper right after the page; it is one undo', () async {
    final doc = await threePages();
    await doc.setPaper(PaperStyle.grid);
    final copy = await doc.duplicatePage(0);
    expect(doc.pageCount, 5);
    expect(doc.pages[1], copy);
    expect(doc.activePageIndex, 1);
    expect(firstY(doc, 1), 100);
    expect(copy.paper, PaperStyle.grid);
    expect(copy.undoNote, 'Undo Duplicate Page');
    await doc.close();
    final reopened = await NotebookLibraryStore.open(tmp);
    final nb = reopened.notebooks.first;
    expect(nb.pageIds, ['p1', 'p5', 'p2', 'p3', 'p4']);
    expect(nb.paperOf('p5'), PaperStyle.grid);
  });

  test('reorder moves the page and keeps the same page active', () async {
    final doc = await threePages();
    doc.setActivePage(2);
    final active = doc.activeController;
    await doc.movePage(2, 0);
    expect([firstY(doc, 0), firstY(doc, 1), firstY(doc, 2)], [300, 100, 200]);
    expect(doc.activeController, active);
    await doc.close();
    expect((await NotebookLibraryStore.open(tmp)).notebooks.first.pageIds, ['p3', 'p1', 'p2', 'p4']);
  });

  testWidgets('the page list: delete offers Undo, and tapping a page opens it', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1024, 1366));
    final doc = (await tester.runAsync(threePages))!;
    var opened = -1;
    await tester.pumpWidget(CupertinoApp(
        home: Builder(
            builder: (context) => CupertinoButton(
                  child: const Text('Open'),
                  onPressed: () => Navigator.of(context).push(CupertinoPageRoute<void>(
                      builder: (_) => PageManagerScreen(document: doc, onOpenPage: (i) => opened = i))),
                ))));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('4 Pages'), findsOneWidget);

    // Wait for the file work to finish rather than a fixed time: CI machines are slower.
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 300 && !done(); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump();
      }
    }

    await tester.runAsync(() => tester.tap(find.bySemanticsLabel('Delete Page 2')));
    await until(() => doc.pageCount == 3 && find.text('Page 2 deleted').evaluate().isNotEmpty);
    await tester.pump();
    expect(find.text('Page 2 deleted'), findsOneWidget);
    expect(doc.pageCount, 3);

    await tester.runAsync(() => tester.tap(find.text('Undo')));
    await until(() => doc.pageCount == 4 && find.text('Add Page').evaluate().isNotEmpty);
    await tester.pump();
    expect(doc.pageCount, 4);
    expect(find.text('Add Page'), findsOneWidget);

    await tester.tap(find.bySemanticsLabel('Page 3'));
    await tester.pumpAndSettle();
    expect(opened, 2);
    await tester.runAsync(doc.close);
  });
}
