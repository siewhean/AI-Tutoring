import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/notebook/notebook_controller.dart';
import 'package:learning_app/notebook/notebook_screen.dart';
import 'package:learning_app/notebook/page_nav.dart';

void main() {
  late Directory tmp;
  late NotebookController c;
  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('pages');
    c = await NotebookController.open(File('${tmp.path}/p2.jsonl'), pageId: 'p2');
  });
  tearDown(() async {
    await c.close();
    tmp.deleteSync(recursive: true);
  });

  Future<void> pump(WidgetTester tester, PageNav nav) async {
    await tester.binding.setSurfaceSize(const Size(1024, 1366));
    await tester.pumpWidget(CupertinoApp(home: NotebookScreen(controller: c, title: 'Page 2', pages: nav)));
  }

  testWidgets('the middle page offers previous and next', (tester) async {
    final calls = <String>[];
    await pump(
        tester,
        PageNav(
            number: 2,
            count: 3,
            onPrevious: () => calls.add('prev'),
            onNext: () => calls.add('next'),
            onAdd: () => calls.add('add')));
    expect(find.text('Page 2 of 3'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Previous page'));
    await tester.tap(find.bySemanticsLabel('Next page'));
    expect(find.bySemanticsLabel('New page'), findsNothing);
    expect(calls, ['prev', 'next']);
  });

  testWidgets('the last page offers a new page; the first has no previous', (tester) async {
    final calls = <String>[];
    await pump(
        tester, PageNav(number: 1, count: 1, onPrevious: () => calls.add('prev'), onAdd: () => calls.add('add')));
    await tester.tap(find.bySemanticsLabel('Previous page'));
    await tester.tap(find.bySemanticsLabel('New page'));
    expect(calls, ['add']);
  });

  testWidgets('a single-page screen shows no page bar', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1024, 1366));
    await tester.pumpWidget(CupertinoApp(home: NotebookScreen(controller: c, title: 'Page 1')));
    expect(find.byType(PageNavBar), findsNothing);
  });
}
