import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/notebook/notebook_controller.dart';
import 'package:learning_app/notebook/notebook_prefs.dart';
import 'package:learning_app/notebook/notebook_screen.dart';
import 'package:learning_app/notebook/pencil_input.dart';
import 'package:learning_app/notebook/tool_glyphs.dart';

import 'settle.dart';

const _buttons = ['Notebooks', 'Undo', 'Redo', 'Eraser', 'Lasso', 'More'];

void main() {
  late Directory tmp;
  late NotebookController c;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('toolbar');
    c = await NotebookController.open(File('${tmp.path}/p1.jsonl'));
  });
  tearDown(() async {
    await c.close();
    tmp.deleteSync(recursive: true);
  });

  Future<void> pump(WidgetTester tester, Size size) async {
    await tester.binding.setSurfaceSize(size);
    await tester.pumpWidget(CupertinoApp(home: NotebookScreen(controller: c, title: 'Page 1')));
  }

  Finder pen() => find.bySemanticsLabel(RegExp('^Pen,'));
  Finder highlighter() => find.bySemanticsLabel(RegExp('^Highlighter,'));

  // iPad Air 5 landscape and portrait, iPad Pro 12.9 landscape and portrait, a split view.
  for (final size in const [Size(1180, 820), Size(820, 1180), Size(1366, 1024), Size(1024, 1366), Size(694, 820)]) {
    testWidgets('no toolbar button sits in the top-centre system strip at $size', (tester) async {
      await pump(tester, size);
      final mid = size.width / 2;
      const half = 160 / 2;
      final all = [
        for (final l in _buttons) find.bySemanticsLabel(l),
        pen(),
        highlighter(),
        find.text('Hint'),
        find.text('Ask'),
      ];
      for (final f in all) {
        expect(f, findsOneWidget);
        final r = tester.getRect(f);
        if (r.top > 200) continue; // only the toolbar rows matter
        final overlaps = r.right > mid - half && r.left < mid + half;
        expect(overlaps, isFalse, reason: '$f at $r is inside the strip ${mid - half}..${mid + half}');
      }
    });
  }

  testWidgets('every tool symbol is drawn at 24 points, centred in its button', (tester) async {
    await pump(tester, const Size(1180, 820));
    final glyphs = find.byType(ToolGlyph);
    expect(glyphs, findsNWidgets(5));
    for (final e in glyphs.evaluate()) {
      final r = tester.getRect(find.byWidget(e.widget));
      expect(r.size, const Size(24, 24));
      final button = tester.getRect(find.ancestor(of: find.byWidget(e.widget), matching: find.byType(Container)).first);
      expect(r.center.dx, closeTo(button.center.dx, 0.01));
      expect(r.center.dy, closeTo(button.center.dy, 0.01));
    }
  });

  testWidgets('the options popover hangs under the button that opened it', (tester) async {
    await pump(tester, const Size(1180, 820));
    await tester.tap(pen()); // pen is already in hand, so this opens its options
    await tester.pump();
    var button = tester.getRect(pen());
    var popover = tester.getRect(find.byType(ToolOptions));
    expect(popover.top, greaterThanOrEqualTo(button.bottom));
    expect(popover.top - button.bottom, lessThan(16));
    expect(popover.left, closeTo(button.left - 8, 1));

    // Switching tools with the options open moves them to the new tool's button.
    await tester.tap(highlighter());
    await tester.pump();
    expect(c.optionsFor, Tool.highlighter);
    button = tester.getRect(highlighter());
    popover = tester.getRect(find.byType(ToolOptions));
    expect(popover.left, closeTo(button.left - 8, 1));
    expect(find.text('Snap shapes when held'), findsNothing);

    // And its choices still answer taps.
    await tester.tap(find.bySemanticsLabel('Mint'));
    await tester.pump();
    expect(c.highlightColor, 1);
  });

  testWidgets('the popover stays clear of the top centre at every width', (tester) async {
    for (final size in const [Size(1180, 820), Size(820, 1180)]) {
      await pump(tester, size);
      if (c.optionsFor == null) c.tapTool(Tool.pen);
      await tester.pump();
      final r = tester.getRect(find.byType(ToolOptions));
      expect(r.left, greaterThanOrEqualTo(0));
      expect(r.right, lessThanOrEqualTo(size.width));
    }
  });

  testWidgets('the touch that closes the tool options draws nothing; the next one draws', (tester) async {
    await pump(tester, const Size(1180, 820));
    c.tapTool(Tool.pen);
    await tester.pump();
    expect(find.byType(ToolOptions), findsOneWidget);
    final canvas = tester.getRect(find.byType(Listener).last);
    final at = canvas.center + const Offset(0, 150);

    final g = await tester.createGesture(kind: PointerDeviceKind.stylus);
    await g.down(at);
    await g.moveBy(const Offset(40, 0));
    await g.moveBy(const Offset(40, 0));
    await g.up();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byType(ToolOptions), findsNothing);
    expect(c.page.strokes, isEmpty, reason: 'the closing touch only closes the options');

    final g2 = await tester.createGesture(kind: PointerDeviceKind.stylus);
    await g2.down(at);
    await g2.moveBy(const Offset(40, 0));
    await g2.moveBy(const Offset(40, 0));
    await liftAndSettle(tester, g2.up, () => c.page.strokes.length == 1, c: c);
    expect(c.page.strokes, hasLength(1));
  });

  group('Pencil double tap', () {
    test('"show colour palette" opens and closes the options of the tool in hand', () {
      c.pencilDoubleTap(PencilTapAction.showColorPalette);
      expect(c.optionsFor, Tool.pen);
      c.pencilDoubleTap(PencilTapAction.showColorPalette);
      expect(c.optionsFor, isNull);
      c.setTool(Tool.highlighter);
      c.pencilDoubleTap(PencilTapAction.showColorPalette);
      expect(c.optionsFor, Tool.highlighter);
    });

    test('the lasso has no options, so "show colour palette" leaves it alone', () {
      c.setTool(Tool.lasso);
      c.pencilDoubleTap(PencilTapAction.showColorPalette);
      expect(c.optionsFor, isNull);
      expect(c.tool, Tool.lasso);
    });

    test('switching to the eraser with the pen popover open shows the eraser options', () {
      c.tapTool(Tool.pen);
      expect(c.optionsFor, Tool.pen);
      c.pencilDoubleTap(PencilTapAction.switchEraser);
      expect(c.tool, Tool.eraser);
      expect(c.optionsFor, Tool.eraser);
      c.closeOptions();
      c.pencilDoubleTap(PencilTapAction.switchEraser);
      expect(c.optionsFor, isNull);
    });
  });

  testWidgets('picking a tool shows its name at the top for a moment', (tester) async {
    await pump(tester, const Size(1180, 820));
    await tester.tap(find.bySemanticsLabel('Lasso'));
    await tester.pump();
    expect(find.text('Lasso'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.text('Lasso'), findsNothing);
  });

  testWidgets('the tools move to a side, open their options beside them, and drag back to the top bar', (tester) async {
    const size = Size(1180, 820);
    await pump(tester, size);
    await tester.runAsync(() => c.prefs.setToolPlace(ToolPlace.right));
    await tester.pumpWidget(CupertinoApp(home: NotebookScreen(controller: c, title: 'Page 2')));
    await tester.pump();
    await tester.pump();

    final p = tester.getRect(pen()), h = tester.getRect(highlighter());
    expect(p.right, greaterThan(size.width - 80), reason: 'down the right side');
    expect(h.top, greaterThan(p.top), reason: 'in a column');
    expect(p.top, greaterThan(200), reason: 'out of the top bar');

    await tester.tap(pen()); // pen already in hand: opens its options
    await tester.pump();
    expect(tester.getRect(find.byType(ToolOptions)).right, lessThanOrEqualTo(p.left));

    // Drag the handle to the bottom left.
    c.closeOptions();
    await tester.pump();
    final handle = tester.getCenter(find.bySemanticsLabel('Move Tools'));
    await tester.dragFrom(handle, Offset(80 - handle.dx, size.height - 60 - handle.dy));
    await tester.pump();
    expect(c.prefs.toolPlace, ToolPlace.bottomLeft);
    final q = tester.getRect(pen());
    expect(q.left, lessThan(120));
    expect(q.bottom, greaterThan(size.height - 140));

    // And up to the top left: back into the top bar.
    final h2 = tester.getCenter(find.bySemanticsLabel('Move Tools'));
    await tester.dragFrom(h2, Offset(60 - h2.dx, 160 - h2.dy));
    await tester.pump();
    expect(c.prefs.toolPlace, ToolPlace.topLeft);
    expect(find.bySemanticsLabel('Move Tools'), findsNothing);
    expect(tester.getRect(pen()).top, lessThan(80));
  });

  testWidgets('press and hold the tools in the top bar, then drag them to the right side and back', (tester) async {
    const size = Size(1180, 820);
    await pump(tester, size);
    await tester.pump();
    c.tapTool(Tool.eraser);
    await tester.pump();

    // Hold the Lasso button still, then drag: the lasso is not picked, the tools move.
    final g = await tester.startGesture(tester.getCenter(find.bySemanticsLabel('Lasso')));
    await tester.pump(const Duration(milliseconds: 450));
    await g.moveTo(Offset(size.width - 40, size.height / 2));
    await tester.pump();
    expect(find.text('Right Side'), findsOneWidget, reason: 'the landing spot is shown');
    await g.up();
    await tester.pump();
    await tester.pump();
    expect(c.prefs.toolPlace, ToolPlace.right);
    expect(c.tool, Tool.eraser, reason: 'a hold is not a tap');
    expect(tester.getRect(pen()).right, greaterThan(size.width - 80));

    // From the palette's buttons, back up into the top bar.
    final g2 = await tester.startGesture(tester.getCenter(highlighter()));
    await tester.pump(const Duration(milliseconds: 450));
    await g2.moveTo(const Offset(80, 30));
    await tester.pump();
    await g2.up();
    await tester.pump();
    await tester.pump();
    expect(c.prefs.toolPlace, ToolPlace.topLeft);
    expect(c.tool, Tool.eraser);

    // A quick tap still picks a tool.
    await tester.tap(find.bySemanticsLabel('Lasso'));
    await tester.pump();
    expect(c.tool, Tool.lasso);
  });

  testWidgets('More shows a panel: picking a tool spot and a switch change things in place', (tester) async {
    await pump(tester, const Size(1180, 820));
    await tester.tap(find.bySemanticsLabel('More'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.bySemanticsLabel('Tools Bottom Right'));
    await tester.tap(find.bySemanticsLabel('Tools Bottom Right'));
    await tester.pumpAndSettle();
    expect(c.prefs.toolPlace, ToolPlace.bottomRight);
    expect(find.text('Tools: Bottom Right. You can also drag the tools by their handle.'), findsOneWidget);

    await tester.ensureVisible(find.text('Draw with Finger'));
    await tester.tap(find.text('Draw with Finger'));
    await tester.pumpAndSettle();
    expect(c.fingerDraws, isTrue);
    expect(find.text('Draw with Finger'), findsOneWidget, reason: 'the panel stays open for switches');

    await tester.tapAt(const Offset(40, 700)); // outside the panel
    await tester.pumpAndSettle();
    expect(find.text('Draw with Finger'), findsNothing);
    expect(tester.getRect(pen()).bottom, greaterThan(700), reason: 'the tools went to the bottom right');
  });
}
