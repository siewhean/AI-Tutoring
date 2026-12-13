import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/library/notebook_library.dart';
import 'package:learning_app/library/notebooks_library_screen.dart';
import 'package:universal_ink/universal_ink.dart';

void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('lib_test'));
  tearDown(() => tmp.deleteSync(recursive: true));

  test('migrates legacy p1.jsonl / p2.jsonl without losing strokes', () async {
    final legacyDir = Directory('${tmp.path}/notebooks')..createSync(recursive: true);
    final p1File = File('${legacyDir.path}/p1.jsonl');
    final nb1 = await SemanticNotebook.open(p1File, pageId: 'p1', width: 768, height: 1024);
    await nb1.apply(NotebookOp(
      opId: 'op-1',
      pageId: 'p1',
      seq: 1,
      author: InkAuthor.student,
      payload: AddStroke(Stroke(
        strokeId: 's-1',
        layer: InkLayer.studentInk,
        tool: 'stylus',
        brushVersion: 'pen-2',
        width: 2.5,
        color: '#1C1C1E',
        points: const [InkPoint(100, 100, 0), InkPoint(140, 120, 16)],
      )),
    ));
    await nb1.close();
    File('${legacyDir.path}/p2.jsonl').writeAsStringSync('');

    final store = await NotebookLibraryStore.open(tmp);
    expect(store.notebooks, hasLength(1));
    final migrated = store.notebooks.first;
    expect(migrated.pageIds, ['p1', 'p2']);

    final reopened = await SemanticNotebook.open(
      store.pageFile(migrated.id, 'p1'),
      pageId: 'p1',
      width: 768,
      height: 1024,
    );
    expect(reopened.page.strokes.keys, ['s-1']);
    await reopened.close();
  });

  test('create, rename, addPage, and delete notebooks persist on disk', () async {
    final store = await NotebookLibraryStore.open(tmp);
    final created = await store.createNotebook(title: 'Quadratics');
    await store.addPage(created.id);
    await store.renameNotebook(created.id, 'Quadratic Equations');

    final reloaded = await NotebookLibraryStore.open(tmp);
    final found = reloaded.byId(created.id)!;
    expect(found.title, 'Quadratic Equations');
    expect(found.pageIds, ['p1', 'p2']);

    await reloaded.deleteNotebook(created.id);
    expect(reloaded.byId(created.id), isNull);
  });

  testWidgets('NotebooksLibraryScreen displays notebooks and opens tapped notebook', (tester) async {
    final store = (await tester.runAsync(() => NotebookLibraryStore.open(tmp)))!;
    NotebookMeta? opened;

    await tester.pumpWidget(CupertinoApp(
      home: NotebooksLibraryScreen(
        store: store,
        onOpenNotebook: (nb) => opened = nb,
      ),
    ));
    await tester.pump();

    expect(find.text('Notebooks'), findsOneWidget);
    expect(find.text('Linear Equations'), findsOneWidget);
    await tester.tap(find.text('Linear Equations'));
    await tester.pump();
    expect(opened?.title, 'Linear Equations');
  });
}
