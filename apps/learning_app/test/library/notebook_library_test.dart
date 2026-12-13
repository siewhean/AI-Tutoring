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

  test('loose pages written after the library existed become a notebook, never lost', () async {
    // Celeste's iPad, 13 Dec: an earlier build made the library (nb-default/p1), then an
    // older build saved today's page as a loose notebooks/p1.jsonl.
    final root = Directory('${tmp.path}/notebooks')..createSync(recursive: true);
    await NotebookLibraryStore.open(tmp);
    File('${root.path}/nb-default/p1.jsonl').writeAsStringSync('{"older":true}\n');
    File('${root.path}/p1.jsonl').writeAsStringSync('{"today":true}\n');
    File('${root.path}/p1.bg.png').writeAsBytesSync([1, 2, 3]);

    final store = await NotebookLibraryStore.open(tmp);
    expect(store.notebooks, hasLength(2));
    final recovered = store.notebooks.first;
    expect(recovered.title, NotebookLibraryStore.recoveredTitle);
    expect(recovered.pageIds, ['p1']);
    expect(store.pageFile(recovered.id, 'p1').readAsStringSync(), '{"today":true}\n');
    expect(File('${root.path}/${recovered.id}/p1.bg.png').readAsBytesSync(), [1, 2, 3]);
    expect(store.pageFile('nb-default', 'p1').readAsStringSync(), '{"older":true}\n');
    expect(File('${root.path}/p1.jsonl').existsSync(), isFalse);

    // Opening again finds nothing loose and keeps both notebooks.
    final again = await NotebookLibraryStore.open(tmp);
    expect([for (final nb in again.notebooks) nb.id], [recovered.id, 'nb-default']);
  });

  test('a lost index never lets loose pages overwrite an old notebook folder', () async {
    final root = Directory('${tmp.path}/notebooks')..createSync(recursive: true);
    Directory('${root.path}/nb-default').createSync();
    File('${root.path}/nb-default/p1.jsonl').writeAsStringSync('{"older":true}\n');
    File('${root.path}/p1.jsonl').writeAsStringSync('{"today":true}\n');

    final store = await NotebookLibraryStore.open(tmp);
    final nb = store.notebooks.single;
    expect(nb.id, isNot('nb-default'));
    expect(store.pageFile(nb.id, 'p1').readAsStringSync(), '{"today":true}\n');
    expect(store.pageFile('nb-default', 'p1').readAsStringSync(), '{"older":true}\n');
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
