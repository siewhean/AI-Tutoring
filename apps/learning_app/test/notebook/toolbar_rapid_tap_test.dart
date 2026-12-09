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
        await tester.pump(const Duration(milliseconds: 40));
        await g.up();
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(c.page.strokes, hasLength(2));
    });
  }
}
