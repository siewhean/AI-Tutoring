import 'dart:io';
import 'dart:ui' show SemanticsAction, SemanticsActionEvent;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/notebook/notebook_controller.dart';
import 'package:learning_app/notebook/notebook_prefs.dart';
import 'package:learning_app/notebook/notebook_screen.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('edit_tools'));
  tearDown(() => tmp.deleteSync(recursive: true));

  test('the tool names in settings are the tools', () {
    expect(NotebookPrefs.toolNames, [for (final t in Tool.values) t.name]);
  });

  test('order and hidden tools are remembered; damaged settings still give every tool', () async {
    final f = File('${tmp.path}/settings.json');
    final prefs = await NotebookPrefs.open(f);
    expect(prefs.toolOrder, NotebookPrefs.toolNames);
    await prefs.setToolOrder(['text', 'pen', 'text', 'bogus']);
    expect(prefs.toolOrder, ['text', 'pen', 'highlighter', 'eraser', 'lasso'], reason: 'each once, none lost');
    expect(await prefs.setToolHidden('lasso', true), isTrue);
    final again = await NotebookPrefs.open(f);
    expect(again.toolOrder.first, 'text');
    expect(again.hiddenTools, {'lasso'});

    for (final t in ['pen', 'highlighter', 'eraser']) {
      expect(await again.setToolHidden(t, true), isTrue);
    }
    expect(await again.setToolHidden('text', true), isFalse, reason: 'the last tool shown stays');
    expect(again.hiddenTools, hasLength(4));

    await f.writeAsString('{"toolOrder": 3, "hiddenTools": ["pen","highlighter","eraser","lasso","text"]}');
    final damaged = await NotebookPrefs.open(f);
    expect(damaged.toolOrder, NotebookPrefs.toolNames);
    expect(damaged.hiddenTools, isEmpty, reason: 'never an empty toolbar');
  });

  testWidgets('More > Tools: hide the Lasso, hide the tool in hand, and move Text first', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1024, 1366));
    final c = (await tester.runAsync(() => NotebookController.open(File('${tmp.path}/p1.jsonl'))))!;
    addTearDown(() => tester.runAsync(c.close));
    await tester.pumpWidget(CupertinoApp(home: NotebookScreen(controller: c, title: 'Page 1')));
    expect(find.bySemanticsLabel('Lasso'), findsOneWidget);

    await tester.tap(find.bySemanticsLabel('More'));
    await tester.pumpAndSettle();
    final lassoSwitch =
        find.descendant(of: find.bySemanticsLabel('Show Lasso'), matching: find.byType(CupertinoSwitch));
    await tester.ensureVisible(lassoSwitch);
    await tester.tap(lassoSwitch);
    await tester.pumpAndSettle();
    expect(c.prefs.hiddenTools, {'lasso'});

    // The pen is in hand: hiding it hands over the first tool still shown.
    expect(c.tool, Tool.pen);
    final penSwitch = find.descendant(of: find.bySemanticsLabel('Show Pen'), matching: find.byType(CupertinoSwitch));
    await tester.ensureVisible(penSwitch);
    await tester.pumpAndSettle();
    await tester.tap(penSwitch);
    await tester.pumpAndSettle();
    expect(c.tool, Tool.highlighter);

    // VoiceOver's Move Up, four times, takes Text from last to first.
    for (var i = 0; i < 4; i++) {
      final node = tester.getSemantics(find.bySemanticsLabel('Reorder Text')).parent!;
      final up = node.getSemanticsData().customSemanticsActionIds!;
      expect(up, isNotEmpty);
      tester.binding.performSemanticsAction(SemanticsActionEvent(
          type: SemanticsAction.customAction, viewId: tester.view.viewId, nodeId: node.id, arguments: up.first));
      await tester.pumpAndSettle();
    }
    expect(c.prefs.toolOrder.first, 'text');

    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Lasso'), findsNothing);
    expect(find.bySemanticsLabel(RegExp(r'^Pen,')), findsNothing);
    final text = tester.getCenter(find.bySemanticsLabel('Text'));
    final eraser = tester.getCenter(find.bySemanticsLabel('Eraser'));
    expect(text.dx, lessThan(eraser.dx), reason: 'Text now comes first');
  });
}
