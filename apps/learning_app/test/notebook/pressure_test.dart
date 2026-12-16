import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/notebook/notebook_controller.dart';
import 'package:learning_app/notebook/notebook_prefs.dart';
import 'package:learning_app/notebook/notebook_screen.dart';

import 'settle.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('pressure'));
  tearDown(() => tmp.deleteSync(recursive: true));

  test('Pressure Sensitivity is on by default and is remembered', () async {
    final f = File('${tmp.path}/settings.json');
    final prefs = await NotebookPrefs.open(f);
    expect(prefs.pressure, isTrue);
    await prefs.setPressure(false);
    expect((await NotebookPrefs.open(f)).pressure, isFalse);
  });

  testWidgets('with Pressure Sensitivity off, a Pencil line keeps one even width', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1024, 1366));
    final c = (await tester.runAsync(() => NotebookController.open(File('${tmp.path}/p1.jsonl'))))!;
    addTearDown(() => tester.runAsync(c.close));
    await tester.pumpWidget(CupertinoApp(home: NotebookScreen(controller: c, title: 'Page 1')));
    await tester.pump();

    Future<void> line(Offset from) async {
      final n = c.page.strokes.length;
      final g = await tester.startGesture(from, kind: PointerDeviceKind.stylus);
      for (var i = 1; i <= 8; i++) {
        await g.moveTo(from + Offset(15.0 * i, 0));
        await tester.pump(const Duration(milliseconds: 8));
      }
      await liftAndSettle(tester, g.up, () => c.page.strokes.length > n, c: c);
    }

    await line(const Offset(300, 400));
    final first = c.page.strokes.values.single.points;
    expect(first.first.pressure, isNull, reason: 'on: whatever the Pencil reports is kept (none here)');

    await c.prefs.setPressure(false);
    await line(const Offset(300, 600));
    final second = c.page.strokes.values.last.points;
    expect(second.every((p) => p.pressure == 0.5), isTrue);
  });
}
