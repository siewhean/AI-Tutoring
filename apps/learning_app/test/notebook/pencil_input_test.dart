import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'settle.dart';
import 'package:learning_app/notebook/notebook_controller.dart';
import 'package:learning_app/notebook/notebook_screen.dart';
import 'package:learning_app/notebook/pencil_input.dart';

void main() {
  group('PencilInput.decode', () {
    test('reads samples as six doubles each', () {
      final e = PencilInput.decode({
        'type': 'samples',
        'phase': 'moved',
        'coalesced': Float64List.fromList([1, 2, 3000, 0.5, 1.2, 0.3, 4, 5, 7000, 0.6, 1.1, 0.4]),
        'predicted': Float64List.fromList([7, 8, 9000, 0.6, 1.0, 0.4]),
      });
      expect(e, isA<PencilSamples>());
      final s = e! as PencilSamples;
      expect(s.coalesced, hasLength(2));
      expect(s.coalesced[1].x, 4);
      expect(s.coalesced[1].timeUs, 7000);
      expect(s.predicted.single.force, 0.6);
      expect(s.coalesced.first.tilt, closeTo(1.5707963 - 1.2, 1e-6));
    });

    test('reads double taps and ignores unknown messages', () {
      expect((PencilInput.decode({'type': 'doubleTap', 'preferred': 'switchPrevious'})! as PencilDoubleTap).action,
          PencilTapAction.switchPrevious);
      expect(PencilInput.decode({'type': 'other'}), isNull);
      expect(PencilInput.decode('junk'), isNull);
    });
  });

  group('on the notebook page', () {
    late Directory tmp;
    late NotebookController c;
    late StreamController<PencilEvent> native;

    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('pencil');
      c = await NotebookController.open(File('${tmp.path}/p1.jsonl'));
      native = StreamController<PencilEvent>.broadcast();
      PencilInput.debugEventsOverride = native.stream;
    });

    tearDown(() async {
      PencilInput.debugEventsOverride = null;
      await native.close();
      await c.close();
      tmp.deleteSync(recursive: true);
    });

    PencilSample at(Offset g, int us) => PencilSample(g.dx, g.dy, us.toDouble(), 0.5, 1.2, 0.3);

    Future<void> drawWithSamples(WidgetTester tester, Tool tool) async {
      await tester.binding.setSurfaceSize(const Size(1024, 1366));
      await tester.pumpWidget(CupertinoApp(home: NotebookScreen(controller: c, title: 'Page 1')));
      c.setTool(tool);
      await tester.pump();
      const start = Offset(300, 500);
      const t0 = 1000000; // microseconds

      final g = await tester.createGesture(kind: PointerDeviceKind.stylus);
      await g.down(start, timeStamp: const Duration(microseconds: t0));
      native.add(PencilSamples('began', [at(start, t0)], const []));
      await tester.pump();
      // One Flutter move per 16 ms frame; four native samples per frame.
      for (var f = 1; f <= 4; f++) {
        native.add(PencilSamples('moved', [
          for (var k = 1; k <= 4; k++)
            at(start + Offset(f * 16.0 - 16 + k * 4, (f * 4 + k) * 1.0), t0 + (f - 1) * 16000 + k * 4000),
        ], [
          at(start + Offset(f * 16.0 + 4, 0), t0 + f * 16000 + 4000)
        ]));
        await g.moveTo(start + Offset(f * 16.0, f * 4.0 * 1.0 + 4), timeStamp: Duration(microseconds: t0 + f * 16000));
        await tester.pump();
      }
      native.add(PencilSamples('ended', [at(start + const Offset(66, 20), t0 + 66000)], const []));
      await liftAndSettle(
          tester, () => g.up(timeStamp: const Duration(microseconds: t0 + 66000)), () => c.page.strokes.isNotEmpty,
          c: c);

      final strokes = c.page.strokes.values.toList();
      expect(strokes, hasLength(1));
      expect(strokes.single.points.length, 18, reason: '1 began + 16 moved + 1 ended native samples');
    }

    testWidgets('a Pencil stroke commits the 240 Hz samples, not the 60 Hz pointer events', (tester) async {
      await drawWithSamples(tester, Tool.pen);
      expect(c.page.strokes.values.single.brushVersion, 'pen-2');
    });

    testWidgets('the highlighter commits the 240 Hz samples too', (tester) async {
      await drawWithSamples(tester, Tool.highlighter);
      expect(c.page.strokes.values.single.isHighlight, isTrue);
    });

    testWidgets('a stroke the native side never reports still commits Flutter\'s own points', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1024, 1366));
      await tester.pumpWidget(CupertinoApp(home: NotebookScreen(controller: c, title: 'Page 1')));
      final g = await tester.createGesture(kind: PointerDeviceKind.stylus);
      await g.down(const Offset(300, 500), timeStamp: const Duration(milliseconds: 1));
      await g.moveTo(const Offset(340, 520), timeStamp: const Duration(milliseconds: 17));
      await liftAndSettle(
          tester, () => g.up(timeStamp: const Duration(milliseconds: 33)), () => c.page.strokes.isNotEmpty,
          c: c);
      expect(c.page.strokes.values.single.points, hasLength(2));
    });

    testWidgets('double tap follows the iPad setting: eraser and back, or previous tool', (tester) async {
      await tester.pumpWidget(CupertinoApp(home: NotebookScreen(controller: c, title: 'Page 1')));
      expect(c.tool, Tool.pen);
      native.add(const PencilDoubleTap(PencilTapAction.switchEraser));
      await tester.pump();
      expect(c.tool, Tool.eraser);
      native.add(const PencilDoubleTap(PencilTapAction.switchEraser));
      await tester.pump();
      expect(c.tool, Tool.pen);

      c.setTool(Tool.lasso);
      native.add(const PencilDoubleTap(PencilTapAction.switchPrevious));
      await tester.pump();
      expect(c.tool, Tool.pen);

      native.add(const PencilDoubleTap(PencilTapAction.ignore));
      await tester.pump();
      expect(c.tool, Tool.pen);
    });
  });
}
