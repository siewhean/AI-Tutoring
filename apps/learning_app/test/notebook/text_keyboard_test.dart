import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/library/notebook_library.dart';
import 'package:learning_app/notebook/notebook_controller.dart';
import 'package:learning_app/notebook/notebook_document.dart';
import 'package:learning_app/notebook/notebook_screen.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('text_kb'));
  tearDown(() => tmp.deleteSync(recursive: true));

  for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.stylus]) {
    testWidgets('in a notebook, a ${kind.name} tap with the text tool brings up the keyboard', (tester) async {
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
      doc.activeController.tapTool(Tool.text);
      await tester.pumpAndSettle();

      await tester.runAsync(() async {
        final g = await tester.startGesture(const Offset(450, 300), kind: kind);
        await g.up();
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();
      expect(find.byType(CupertinoTextField), findsOneWidget);
      final field = tester.state<EditableTextState>(find.byType(EditableText));
      expect(field.widget.focusNode.hasFocus, isTrue);
      expect(tester.testTextInput.isVisible, isTrue, reason: 'the keyboard was asked to show');
    });
  }
}
