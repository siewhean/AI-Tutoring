import 'dart:io';
import 'dart:typed_data';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/design/tokens.dart';
import 'package:learning_app/library/handwriting_search.dart';
import 'package:learning_app/library/notebook_library.dart';
import 'package:learning_app/library/notebooks_library_screen.dart';
import 'package:learning_app/notebook/notebook_controller.dart';
import 'package:learning_app/notebook/notebook_document.dart';
import 'package:learning_app/notebook/notebook_screen.dart';
import 'package:learning_app/notebook/text_layer.dart';
import 'package:learning_app/ocr/printed_text.dart';
import 'package:universal_ink/universal_ink.dart';

/// Reads every picture as the same lines, and counts how often it was asked.
class _FakeReader implements PrintedTextReader {
  _FakeReader(this.lines);
  List<PrintedLine>? lines;
  int reads = 0;

  @override
  Future<List<PrintedLine>?> read(Uint8List png) async {
    reads++;
    return lines;
  }
}

List<InkPoint> hLine(double x0, double x1, double y) => [
      for (var x = x0; x <= x1; x += 10) InkPoint(x, y, ((x - x0) * 2).round(), pressure: 0.5),
    ];

void main() {
  late Directory tmp;
  late NotebookLibraryStore store;
  late _FakeReader reader;
  late HandwritingSearch search;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('search');
    store = await NotebookLibraryStore.open(tmp);
    reader = _FakeReader([
      (text: '2x + 3 = 7', box: const Rect.fromLTWH(0.1, 0.2, 0.5, 0.05)),
      (text: 'subtract 3 from both sides', box: const Rect.fromLTWH(0.1, 0.3, 0.6, 0.05)),
    ]);
    search = HandwritingSearch(store, reader: reader);
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<void> write(String pageId, Future<void> Function(NotebookController c) edit) async {
    final nb = store.notebooks.first;
    final c = await NotebookController.open(store.pageFile(nb.id, pageId), pageId: pageId);
    await edit(c);
    await c.close();
    c.dispose();
  }

  test('matching ignores spaces, case and maths look-alikes', () {
    expect(HandwritingSearch.matches('2x + 3 = 7', '2x+3'), isTrue);
    expect(HandwritingSearch.matches('Subtract 3', 'subtract'), isTrue);
    expect(HandwritingSearch.matches('4 − x = 1', '4-x'), isTrue);
    expect(HandwritingSearch.matches('2x + 3 = 7', 'divide'), isFalse);
  });

  test('finds handwriting on a page, where it is, and reads the page only once', () async {
    await write('p1', (c) => c.commitStroke(hLine(100, 300, 220), tool: 'stylus'));
    final hits = await search.search('2x+3');
    expect(hits, hasLength(1));
    expect(hits.single.notebook.id, store.notebooks.first.id);
    expect(hits.single.pageIndex, 0);
    expect(hits.single.box.left, closeTo(0.1 * Tokens.pageWidth, 0.01));
    expect(hits.single.box.top, closeTo(0.2 * Tokens.pageHeight, 0.01));
    expect(reader.reads, 1);

    await search.search('both sides');
    expect(reader.reads, 1, reason: 'the page has not changed, so its reading is kept');

    await Future<void>.delayed(const Duration(milliseconds: 20));
    await write('p1', (c) => c.commitStroke(hLine(100, 300, 300), tool: 'stylus'));
    await search.search('both sides');
    expect(reader.reads, 2, reason: 'new ink: read again');
  });

  test('typed notes are found even where handwriting cannot be read', () async {
    reader.lines = null; // not on an iPad
    await write('p1', (c) async {
      await c.commitStroke(hLine(100, 300, 220), tool: 'stylus');
      await c.putText(const TextBox(id: 'tb1', at: Offset(40, 400), text: 'Check by substituting'));
    });
    final hits = await search.search('substituting');
    expect(hits, hasLength(1));
    expect(hits.single.box.top, closeTo(400, 0.01));
    expect(await search.search('2x+3'), isEmpty);

    reader.lines = [(text: '2x + 3 = 7', box: const Rect.fromLTWH(0.1, 0.2, 0.5, 0.05))];
    expect(await search.search('2x+3'), hasLength(1), reason: 'nothing was kept while reading was unavailable');
  });

  test('a blank page is never sent to be read', () async {
    expect(await search.search('anything'), isEmpty);
    expect(reader.reads, 0);
  });

  testWidgets('typing in the library search lists pages with the words; a tap opens one', (tester) async {
    await tester.runAsync(() => write('p1', (c) => c.commitStroke(hLine(100, 300, 220), tool: 'stylus')));
    SearchHit? opened;
    await tester.binding.setSurfaceSize(const Size(1180, 820));
    await tester.pumpWidget(CupertinoApp(
      home: NotebooksLibraryScreen(
        store: store,
        onOpenNotebook: (_) {},
        onOpenSearchHit: (h) => opened = h,
        handwritingSearch: search,
      ),
    ));
    await tester.enterText(find.byType(CupertinoSearchTextField), 'both sides');
    await tester.pump(const Duration(milliseconds: 400));
    for (var i = 0; i < 100 && find.text('subtract 3 from both sides').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
    expect(find.text('In Your Writing'), findsOneWidget);
    expect(find.text('subtract 3 from both sides'), findsOneWidget);
    expect(find.text('${store.notebooks.first.title} · Page 1'), findsOneWidget);
    await tester.tap(find.text('subtract 3 from both sides'));
    expect(opened?.pageIndex, 0);

    await tester.enterText(find.byType(CupertinoSearchTextField), 'zzz');
    await tester.pump(const Duration(milliseconds: 400));
    for (var i = 0; i < 100 && find.text('No pages with these words').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
    expect(find.text('No pages with these words'), findsOneWidget);
  });

  testWidgets('a notebook opened from a search shows that page with the words marked', (tester) async {
    tester.view.physicalSize = const Size(1024, 768);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final doc = (await tester.runAsync(() async {
      final meta = store.notebooks.first;
      await store.addPage(meta.id);
      return NotebookDocumentController.open(store, store.byId(meta.id)!);
    }))!;
    addTearDown(() async => tester.runAsync(doc.close));
    const box = Rect.fromLTWH(80, 600, 300, 40);
    await tester.pumpWidget(CupertinoApp(
      home: NotebookScreen.document(document: doc, title: 'Linear Equations', initialPage: 1, initialFound: box),
    ));
    await tester.pump();
    await tester.pump();
    expect(doc.activePageIndex, 1);
    expect(doc.pages[1].found, box);
    expect(find.text('Page 2 of 2'), findsOneWidget);
  });
}
