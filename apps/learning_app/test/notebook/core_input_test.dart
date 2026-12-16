import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/notebook/notebook_controller.dart';
import 'package:learning_app/notebook/notebook_screen.dart';
import 'settle.dart';

void main() {
  late Directory tmp;
  late NotebookController c;
  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('core');
    c = await NotebookController.open(File('${tmp.path}/p1.jsonl'));
  });
  tearDown(() async {
    await c.close();
    tmp.deleteSync(recursive: true);
  });

  Future<Rect> open(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1024, 1366));
    await tester.pumpWidget(CupertinoApp(home: NotebookScreen(controller: c, title: 'Page 1')));
    return tester.getRect(find.byType(ClipRect).last);
  }

  testWidgets('switching tools while the Pencil is down keeps the stroke as started', (tester) async {
    final area = await open(tester);
    final g = await tester.createGesture(kind: PointerDeviceKind.stylus, pointer: 40);
    await g.down(area.center);
    await g.moveTo(area.center + const Offset(40, 0));
    c.setTool(Tool.eraser); // a Pencil double tap mid-stroke
    await tester.pump();
    await g.moveTo(area.center + const Offset(80, 0));
    final before = c.revision;
    await liftAndSettle(tester, g.up, () => c.revision > before, c: c);
    final s = c.page.strokes.values.single;
    expect(s.isHighlight, isFalse);
    expect(s.points.length, greaterThanOrEqualTo(3));
    expect(c.tool, Tool.eraser); // the next stroke erases
  });

  testWidgets('with finger drawing on, a resting palm never draws', (tester) async {
    final area = await open(tester);
    c.fingerDraws = true;
    final at = area.center;
    await tester.sendEventToBinding(
        PointerDownEvent(pointer: 42, position: at, radiusMajor: 60, kind: PointerDeviceKind.touch));
    await tester.sendEventToBinding(PointerMoveEvent(
        pointer: 42, position: at + const Offset(60, 0), radiusMajor: 60, kind: PointerDeviceKind.touch));
    await tester.sendEventToBinding(
        PointerUpEvent(pointer: 42, position: at + const Offset(60, 0), kind: PointerDeviceKind.touch));
    await tester.pump();
    expect(c.page.strokes, isEmpty);
    expect(c.isIdle, isTrue);
  });
}
