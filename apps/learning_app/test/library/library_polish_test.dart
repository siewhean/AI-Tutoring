import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/library/notebook_library.dart';
import 'package:learning_app/library/notebooks_library_screen.dart';
import 'package:learning_app/notebook/notebook_document.dart';
import 'package:universal_ink/universal_ink.dart';

void main() {
  late Directory tmp;
  late DateTime now;
  late NotebookLibraryStore store;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('library');
    now = DateTime.utc(2026, 12, 15, 9);
    store = await NotebookLibraryStore.open(tmp, clock: () => now);
    // The default notebook is "Linear Equations"; two more, each a minute newer.
    now = now.add(const Duration(minutes: 1));
    await store.createNotebook(title: 'algebra practice');
    now = now.add(const Duration(minutes: 1));
    await store.createNotebook(title: 'Fractions');
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  List<String> titles() => [for (final nb in store.sorted) nb.title];

  test('sorts by recently opened, title or date created, and keeps the choice', () async {
    expect(titles(), ['Fractions', 'algebra practice', 'Linear Equations']);

    now = now.add(const Duration(minutes: 1));
    await store.touchNotebook(store.notebooks.firstWhere((n) => n.title == 'Linear Equations').id);
    expect(titles().first, 'Linear Equations', reason: 'opened last');

    await store.setSort(LibrarySort.title);
    expect(titles(), ['algebra practice', 'Fractions', 'Linear Equations'], reason: 'A to Z, any case');

    await store.setSort(LibrarySort.created);
    expect(titles(), ['Fractions', 'algebra practice', 'Linear Equations']);

    final again = await NotebookLibraryStore.open(tmp, clock: () => now);
    expect(again.sort, LibrarySort.created);
  });

  test('closing a notebook saves a picture of page 1 as its cover', () async {
    final meta = store.notebooks.first;
    final doc = await NotebookDocumentController.open(store, meta);
    await doc.activeController.commitStroke(
        [for (var x = 100.0; x <= 300; x += 10) InkPoint(x, 200, x.round(), pressure: 0.5)],
        tool: 'stylus');
    expect(store.coverVersion(meta.id), 0);
    await doc.saveCover();
    await doc.close();
    final f = store.coverFile(meta.id);
    expect(f.existsSync(), isTrue);
    expect(f.lengthSync(), greaterThan(100));
    expect(store.coverVersion(meta.id), 1);
  });

  testWidgets('the library shows covers, sorts from its Sort button, and asks before deleting', (tester) async {
    await tester.runAsync(() async {
      final doc = await NotebookDocumentController.open(store, store.notebooks.first);
      await doc.saveCover();
      await doc.close();
    });
    await tester.binding.setSurfaceSize(const Size(1180, 820));
    await tester.pumpWidget(CupertinoApp(home: NotebooksLibraryScreen(store: store, onOpenNotebook: (_) {})));
    for (var i = 0; i < 50 && find.byType(Image).evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
    expect(find.byType(Image), findsOneWidget, reason: 'one notebook has been closed, so has a cover');

    double x(String title) => tester.getTopLeft(find.text(title)).dx;
    expect(x('Fractions'), lessThan(x('algebra practice')));

    await tester.tap(find.bySemanticsLabel(RegExp('^Sort')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Title'));
    await tester.pumpAndSettle();
    expect(store.sort, LibrarySort.title);
    expect(x('algebra practice'), lessThan(x('Fractions')));

    await tester.tap(find.bySemanticsLabel('Notebook options for Fractions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete Notebook'));
    await tester.pumpAndSettle();
    expect(find.text('Delete Notebook?'), findsOneWidget);
    expect(find.textContaining('"Fractions" and its page will be deleted'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(store.notebooks.any((n) => n.title == 'Fractions'), isTrue);
  });
}
