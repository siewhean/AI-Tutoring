import 'dart:io';
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/design/tokens.dart';
import 'package:learning_app/library/notebook_library.dart';
import 'package:learning_app/notebook/notebook_controller.dart';
import 'package:learning_app/notebook/notebook_document.dart';
import 'package:learning_app/notebook/notebook_screen.dart';
import 'package:learning_app/notebook/page_painters.dart';
import 'package:learning_app/notebook/paper.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('paper'));
  tearDown(() => tmp.deleteSync(recursive: true));

  test('an unknown or missing paper reads as ruled, the paper every page had before', () {
    expect(PaperStyle.fromId(null), PaperStyle.ruled);
    expect(PaperStyle.fromId('lined-pink'), PaperStyle.ruled);
    expect(PaperStyle.fromId('dots'), PaperStyle.dots);
    expect(PaperStyle.gridSpacing * 42, Tokens.pageWidth, reason: '5 mm squares across an A4 width');
  });

  test('one page, then the whole notebook: saved, kept on reopen, and used by new pages', () async {
    final store = await NotebookLibraryStore.open(tmp);
    var doc = await NotebookDocumentController.open(store, store.notebooks.first);
    await doc.addPage();
    doc.setActivePage(0);
    expect(doc.pages.map((p) => p.paper), [PaperStyle.ruled, PaperStyle.ruled]);

    await doc.setPaper(PaperStyle.grid);
    expect(doc.pages.map((p) => p.paper), [PaperStyle.grid, PaperStyle.ruled], reason: 'this page only');

    final reopened = await NotebookLibraryStore.open(tmp);
    expect(reopened.notebooks.first.paperOf('p1'), PaperStyle.grid);
    expect(reopened.notebooks.first.paperOf('p2'), PaperStyle.ruled);

    await doc.setPaper(PaperStyle.dots, allPages: true);
    expect(doc.pages.map((p) => p.paper), [PaperStyle.dots, PaperStyle.dots]);
    final added = await doc.addPage();
    expect(added.paper, PaperStyle.dots, reason: 'new pages take the notebook paper');
    await doc.close();

    doc = await NotebookDocumentController.open(store, store.notebooks.first);
    expect(doc.pages.map((p) => p.paper), [PaperStyle.dots, PaperStyle.dots, PaperStyle.dots]);
    await doc.close();
  });

  test('each paper draws its own lines; blank draws none', () async {
    Future<int> pixel(PaperStyle style, double x, double y) async {
      final tmpPage = Directory.systemTemp.createTempSync('pp');
      final c = await NotebookController.open(File('${tmpPage.path}/p1.jsonl'));
      final rec = ui.PictureRecorder();
      CommittedInkPainter(
        page: c.page,
        revision: 0,
        paper: const Color(0xFFFFFFFF),
        rule: const Color(0xFF000000),
        paperStyle: style,
        eraseVersion: 0,
        lines: null,
        region: null,
      ).paint(Canvas(rec), const Size(Tokens.pageWidth, Tokens.pageHeight));
      final img = await rec.endRecording().toImage(Tokens.pageWidth.toInt(), Tokens.pageHeight.toInt());
      final data = (await img.toByteData())!;
      await c.close();
      tmpPage.deleteSync(recursive: true);
      return data.getUint32((y.round() * img.width + x.round()) * 4);
    }

    const white = 0xFFFFFFFF;
    const g = PaperStyle.gridSpacing;
    const rule = Tokens.ruleSpacing * 4;
    expect(await pixel(PaperStyle.ruled, 300, rule), isNot(white));
    expect(await pixel(PaperStyle.blank, 300, rule), white);
    expect(await pixel(PaperStyle.grid, (g * 10).floorToDouble(), 300), isNot(white));
    expect(await pixel(PaperStyle.dots, (g * 10).roundToDouble(), (g * 10).roundToDouble()), isNot(white));
    expect(await pixel(PaperStyle.dots, g * 10.5, g * 10.5), white, reason: 'between the dots');
  });

  testWidgets('More, then the Grid picture, puts this page on grid paper', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1024, 1366));
    final c = (await tester.runAsync(() => NotebookController.open(File('${tmp.path}/p1.jsonl'))))!;
    await tester.pumpWidget(CupertinoApp(home: NotebookScreen(controller: c, title: 'Page 1')));
    await tester.tap(find.bySemanticsLabel('More'));
    await tester.pumpAndSettle();
    expect(tester.getSemantics(find.bySemanticsLabel('Ruled paper')), isSemantics(isSelected: true),
        reason: 'the current paper is marked');
    await tester.tap(find.text('Grid'));
    await tester.pumpAndSettle();
    expect(c.paper, PaperStyle.grid);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    final painter = tester
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .map((w) => w.painter)
        .whereType<CommittedInkPainter>()
        .single;
    expect(painter.paperStyle, PaperStyle.grid);
    await tester.runAsync(c.close);
  });
}
