import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/notebook/notebook_controller.dart';
import 'package:learning_app/notebook/notebook_screen.dart';
import 'package:universal_ink/universal_ink.dart';

void main() {
  for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.stylus]) {
    testWidgets('10 quick taps on Undo undo 10 strokes ($kind)', (tester) async {
      final tmp = Directory.systemTemp.createTempSync('rapid');
      final c = (await tester.runAsync(() => NotebookController.open(File('${tmp.path}/p1.jsonl'))))!;
      await tester.runAsync(() async {
        for (var i = 0; i < 12; i++) {
          await c.commitStroke([InkPoint(100, 100.0 + i * 20, 0), InkPoint(160, 100.0 + i * 20, 16)], tool: 'stylus');
        }
      });
      await tester.binding.setSurfaceSize(const Size(1024, 1366));
      await tester.pumpWidget(CupertinoApp(home: NotebookScreen(controller: c, title: 'Page 1')));
      final undo = tester.getCenter(find.bySemanticsLabel('Undo'));
      for (var i = 0; i < 10; i++) {
        final g = await tester.startGesture(undo, kind: kind, pointer: 100 + i);
        await tester.pump(const Duration(milliseconds: 15));
        await g.up();
        await tester.pump(const Duration(milliseconds: 15));
      }
      expect(c.page.strokes, hasLength(2));
    });
  }

  testWidgets('a quick tap that iPadOS cancels still undoes; a cancelled drag does not', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('cancel');
    final c = (await tester.runAsync(() => NotebookController.open(File('${tmp.path}/p1.jsonl'))))!;
    await tester.runAsync(() async {
      for (var i = 0; i < 12; i++) {
        await c.commitStroke([InkPoint(100, 100.0 + i * 20, 0), InkPoint(160, 100.0 + i * 20, 16)], tool: 'stylus');
      }
    });
    await tester.binding.setSurfaceSize(const Size(1180, 820));
    await tester.pumpWidget(CupertinoApp(home: NotebookScreen(controller: c, title: 'Page 1')));
    final undo = tester.getCenter(find.bySemanticsLabel('Undo'));
    // As measured on the iPad: every second quick tap ends in a cancel about 70 ms in.
    var t = const Duration(seconds: 1);
    for (var i = 0; i < 10; i++) {
      final g = await tester.createGesture(pointer: 200 + i);
      await g.down(undo, timeStamp: t);
      t += Duration(milliseconds: i.isOdd ? 70 : 15);
      await tester.pump(const Duration(milliseconds: 15));
      if (i.isOdd) {
        await g.cancel(timeStamp: t);
      } else {
        await g.up(timeStamp: t);
      }
      t += const Duration(milliseconds: 15);
      await tester.pump(const Duration(milliseconds: 15));
    }
    expect(c.page.strokes, hasLength(2));

    final g = await tester.startGesture(undo, pointer: 300);
    await g.moveBy(const Offset(0, 40));
    await g.cancel();
    await tester.pump();
    expect(c.page.strokes, hasLength(2), reason: 'a drag that the system took is not a tap');

    final slow = await tester.createGesture(pointer: 301);
    await slow.down(undo, timeStamp: const Duration(seconds: 5));
    await tester.pump(const Duration(milliseconds: 600));
    await slow.cancel(timeStamp: const Duration(seconds: 5, milliseconds: 600));
    await tester.pump();
    expect(c.page.strokes, hasLength(2), reason: 'a long press that was cancelled is not a tap');
  });
}
