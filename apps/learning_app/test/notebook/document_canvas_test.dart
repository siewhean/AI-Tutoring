import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/library/notebook_library.dart';
import 'package:learning_app/notebook/notebook_controller.dart';
import 'package:learning_app/notebook/notebook_document.dart';
import 'package:learning_app/notebook/notebook_screen.dart';
import 'package:universal_ink/universal_ink.dart';

void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('doc_canvas'));
  tearDown(() => tmp.deleteSync(recursive: true));

  testWidgets('multi-page DocumentCanvas adds pages and draws on active page', (tester) async {
    tester.view.physicalSize = const Size(1024, 768);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final doc = (await tester.runAsync(() async {
      final store = await NotebookLibraryStore.open(tmp);
      final meta = store.notebooks.first;
      await store.addPage(meta.id);
      return NotebookDocumentController.open(store, store.byId(meta.id)!);
    }))!;
    addTearDown(() async {
      await tester.runAsync(doc.close);
    });

    await tester.pumpWidget(CupertinoApp(
      home: NotebookScreen.document(document: doc, title: 'Linear Equations'),
    ));
    await tester.pump();

    expect(doc.pageCount, 2);
    expect(find.text('Page 1 of 2'), findsOneWidget);
    expect(find.byType(DocumentCanvas), findsOneWidget);

    await tester.runAsync(() async {
      final g = await tester.startGesture(const Offset(450, 260), kind: PointerDeviceKind.stylus);
      await g.moveTo(const Offset(520, 280));
      await g.up();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();
    expect(doc.pages[0].page.strokes, hasLength(1));

    await tester.tap(find.bySemanticsLabel('Next page'));
    await tester.pump();
    expect(find.text('Page 2 of 2'), findsOneWidget);
  });

  testWidgets('in a notebook, the touch that closes the tool options draws on no page', (tester) async {
    tester.view.physicalSize = const Size(1024, 768);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final doc = (await tester.runAsync(() async {
      final store = await NotebookLibraryStore.open(tmp);
      final meta = store.notebooks.first;
      return NotebookDocumentController.open(store, store.byId(meta.id)!);
    }))!;
    addTearDown(() async {
      await tester.runAsync(doc.close);
    });
    await tester.pumpWidget(CupertinoApp(home: NotebookScreen.document(document: doc, title: 'Notes')));
    await tester.pump();
    doc.activeController.tapTool(Tool.pen); // pen in hand: opens its options
    await tester.pump();
    expect(find.byType(ToolOptions), findsOneWidget);

    await tester.runAsync(() async {
      final g = await tester.startGesture(const Offset(450, 400), kind: PointerDeviceKind.stylus);
      await g.moveTo(const Offset(520, 420));
      await g.up();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    expect(find.byType(ToolOptions), findsNothing);
    expect(doc.pages[0].page.strokes, isEmpty);
  });

  testWidgets('a palm that lands just before the Pencil does not shift the pages', (tester) async {
    tester.view.physicalSize = const Size(1024, 768);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final doc = (await tester.runAsync(() async {
      final store = await NotebookLibraryStore.open(tmp);
      final meta = store.notebooks.first;
      await store.addPage(meta.id);
      return NotebookDocumentController.open(store, store.byId(meta.id)!);
    }))!;
    addTearDown(() async {
      await tester.runAsync(doc.close);
    });
    await tester.pumpWidget(CupertinoApp(home: NotebookScreen.document(document: doc, title: 'Notes')));
    await tester.pump();

    Future<void> stroke() => tester.runAsync(() async {
          final g = await tester.startGesture(const Offset(450, 300), kind: PointerDeviceKind.stylus, pointer: 50);
          await g.moveTo(const Offset(520, 300));
          await g.up();
          await Future<void>.delayed(const Duration(milliseconds: 50));
        });

    await stroke(); // where a stroke lands with no hand on the glass
    await tester.pumpAndSettle();

    // The side of the hand lands, slides a little, then the Pencil writes.
    final palm = await tester.startGesture(const Offset(600, 600), kind: PointerDeviceKind.touch, pointer: 51);
    await palm.moveTo(const Offset(600, 588));
    await tester.pump();
    await stroke();
    await palm.up();
    await tester.pumpAndSettle();

    final strokes = doc.pages[0].page.strokes.values.toList();
    expect(strokes, hasLength(2));
    expect(strokes[1].points.first.y, closeTo(strokes[0].points.first.y, 0.01),
        reason: 'the hand slid the pages 12 points; that is put back');
  });

  testWidgets('a selection bar keeps its size when the notebook is zoomed in', (tester) async {
    tester.view.physicalSize = const Size(1024, 768);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final doc = (await tester.runAsync(() async {
      final store = await NotebookLibraryStore.open(tmp);
      final meta = store.notebooks.first;
      await store.addPage(meta.id);
      final d = await NotebookDocumentController.open(store, store.byId(meta.id)!);
      await d.pages[0].commitStroke([for (var x = 300.0; x <= 420; x += 10) InkPoint(x, 300, x.round(), pressure: 0.5)],
          tool: 'stylus');
      return d;
    }))!;
    addTearDown(() async {
      await tester.runAsync(doc.close);
    });
    await tester.pumpWidget(CupertinoApp(home: NotebookScreen.document(document: doc, title: 'Notes')));
    await tester.pump();
    final c = doc.pages[0];
    c.setTool(Tool.lasso);
    c.select(c.page.strokes.keys.toSet());
    await tester.pump();
    final before = tester.getRect(find.bySemanticsLabel('Copy'));

    // Pinch out to about 2x.
    final a = await tester.startGesture(const Offset(400, 400), pointer: 60);
    final b = await tester.startGesture(const Offset(500, 400), pointer: 61);
    for (var i = 1; i <= 10; i++) {
      await a.moveTo(Offset(400 - 5.0 * i, 400));
      await b.moveTo(Offset(500 + 5.0 * i, 400));
      await tester.pump();
    }
    await a.up();
    await b.up();
    await tester.pumpAndSettle();
    expect(find.textContaining('%'), findsWidgets, reason: 'the notebook is zoomed');
    final after = tester.getRect(find.bySemanticsLabel('Copy'));
    expect(after.width, closeTo(before.width, 0.5));
    expect(after.height, closeTo(before.height, 0.5));

    // The zoom level shows while zooming, then fades a moment after the fingers lift.
    double badge() => tester
        .widget<AnimatedOpacity>(find.ancestor(of: find.textContaining('%'), matching: find.byType(AnimatedOpacity)))
        .opacity;
    expect(badge(), 1);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(badge(), 0);
  });

  testWidgets('with Pinch to Zoom off, two fingers scroll but never zoom', (tester) async {
    tester.view.physicalSize = const Size(1024, 768);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final doc = (await tester.runAsync(() async {
      final store = await NotebookLibraryStore.open(tmp);
      final d = await NotebookDocumentController.open(store, store.notebooks.first);
      await d.activeController.prefs.setPinchZoom(false);
      return d;
    }))!;
    addTearDown(() async {
      await tester.runAsync(doc.close);
    });
    await tester.pumpWidget(CupertinoApp(home: NotebookScreen.document(document: doc, title: 'Notes')));
    await tester.pump();
    Rect pageRect() => tester.getRect(find.bySemanticsLabel(RegExp('^Notebook page')).first);
    final before = pageRect();
    final a = await tester.startGesture(const Offset(400, 400), pointer: 80);
    final b = await tester.startGesture(const Offset(500, 400), pointer: 81);
    for (var i = 1; i <= 10; i++) {
      await a.moveTo(Offset(400 - 5.0 * i, 400));
      await b.moveTo(Offset(500 + 5.0 * i, 400));
      await tester.pump();
    }
    expect(pageRect().width, closeTo(before.width, 0.5), reason: 'spreading two fingers does not zoom');
    await a.up();
    await b.up();
    await tester.pumpAndSettle();
    expect(pageRect().width, closeTo(before.width, 0.5));
  });
}
