import 'dart:io';
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/design/tokens.dart';
import 'package:learning_app/notebook/highlighter.dart';
import 'package:learning_app/notebook/notebook_controller.dart';
import 'package:learning_app/notebook/notebook_screen.dart';
import 'package:learning_app/notebook/page_painters.dart';
import 'package:universal_ink/universal_ink.dart';
import 'settle.dart';

void main() {
  group('Highlighter', () {
    test('a straight mark runs evenly from start to end', () {
      final pts = Highlighter.straight(const InkPoint(0, 0, 0), const InkPoint(20, 0, 100));
      expect(pts.first.x, 0);
      expect(pts.last.x, 20);
      expect(pts.every((p) => p.y == 0), isTrue);
      expect(pts.length, greaterThanOrEqualTo(10));
    });

    test('a dot is not long enough to straighten', () {
      expect(Highlighter.longEnough(const [InkPoint(0, 0, 0), InkPoint(3, 2, 10)]), isFalse);
      expect(Highlighter.longEnough(const [InkPoint(0, 0, 0), InkPoint(30, 2, 10)]), isTrue);
    });

    test('highlighter marks never join a handwriting line', () {
      Stroke s(String id, String brush) => Stroke(
            strokeId: id,
            layer: InkLayer.studentInk,
            tool: 'stylus',
            brushVersion: brush,
            width: 2,
            color: '#000000',
            points: const [InkPoint(100, 100, 0), InkPoint(160, 100, 10)],
          );
      final lines = groupLines([s('ink', 'pen-2'), s('hl', 'highlighter-1')]);
      expect(lines.expand((l) => l), ['ink']);
    });
  });

  group('on the notebook page', () {
    late Directory tmp;
    late NotebookController c;
    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('hl');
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

    testWidgets('the highlighter draws a wide translucent mark in its own colour', (tester) async {
      final area = await open(tester);
      await tester.tap(find.bySemanticsLabel(RegExp('^Highlighter')));
      await tester.pump();
      expect(c.tool, Tool.highlighter);

      final g = await tester.createGesture(kind: PointerDeviceKind.stylus, pointer: 20);
      await g.down(area.center);
      await g.moveTo(area.center + const Offset(60, 4));
      await g.moveTo(area.center + const Offset(120, -3));
      final before = c.revision;
      await liftAndSettle(tester, g.up, () => c.revision > before, c: c);

      final s = c.page.strokes.values.single;
      expect(s.isHighlight, isTrue);
      expect(s.color, Tokens.highlightColorHex[c.highlightColor]);
      expect(s.width, Tokens.highlightWidths[c.highlightSize]);
    });

    testWidgets('holding still straightens the mark, and moving on swings its end', (tester) async {
      final area = await open(tester);
      c.setTool(Tool.highlighter);
      await tester.pump();

      final g = await tester.createGesture(kind: PointerDeviceKind.stylus, pointer: 21);
      await g.down(area.center);
      await g.moveTo(area.center + const Offset(40, 15));
      await g.moveTo(area.center + const Offset(80, -10));
      await g.moveTo(area.center + const Offset(120, 0));
      await tester.pump(const Duration(milliseconds: 800)); // hold
      await g.moveTo(area.center + const Offset(150, 0)); // swing the end
      final before = c.revision;
      await liftAndSettle(tester, g.up, () => c.revision > before, c: c);

      final pts = c.page.strokes.values.single.points;
      final y0 = pts.first.y;
      expect(pts.every((p) => (p.y - y0).abs() < 0.01), isTrue, reason: 'one straight, level line');
      expect(pts.last.x - pts.first.x, greaterThan(100));
    });
  });

  test('two marks of one colour do not darken where they overlap', () async {
    final tmp = Directory.systemTemp.createTempSync('hl');
    final c = await NotebookController.open(File('${tmp.path}/p1.jsonl'));
    c.setTool(Tool.highlighter);
    List<InkPoint> across(double y) => [for (var x = 100.0; x <= 400; x += 10) InkPoint(x, y, x.round())];
    await c.commitStroke(across(200), tool: 'stylus', highlight: true);
    await c.commitStroke(across(210), tool: 'stylus', highlight: true); // overlaps the first
    final rec = ui.PictureRecorder();
    CommittedInkPainter(
      page: c.page,
      revision: c.revision,
      paper: const Color(0xFFFFFFFF),
      rule: const Color(0x00000000),
      eraseVersion: 0,
      lines: null,
      region: null,
    ).paint(Canvas(rec), const Size(Tokens.pageWidth, Tokens.pageHeight));
    final img = await rec.endRecording().toImage(Tokens.pageWidth.toInt(), Tokens.pageHeight.toInt());
    final data = (await img.toByteData())!;
    int pixel(int x, int y) => data.getUint32((y * img.width + x) * 4);
    final both = pixel(250, 205), one = pixel(250, 200 - c.highlightWidth ~/ 2 + 2);
    expect(both, isNot(0xFFFFFFFF), reason: 'the overlap is highlighted');
    expect(both, one, reason: 'and no darker than one mark');
    await c.close();
    tmp.deleteSync(recursive: true);
  });
}
