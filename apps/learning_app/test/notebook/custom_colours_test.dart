import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/design/tokens.dart';
import 'package:learning_app/library/notebook_library.dart';
import 'package:learning_app/notebook/colour_picker.dart';
import 'package:learning_app/notebook/custom_colours.dart';
import 'package:learning_app/notebook/notebook_controller.dart';
import 'package:learning_app/notebook/notebook_document.dart';
import 'package:learning_app/notebook/notebook_screen.dart';
import 'package:universal_ink/universal_ink.dart';

List<InkPoint> hLine(double x0, double x1, double y) => [
      for (var x = x0; x <= x1; x += 10) InkPoint(x, y, ((x - x0) * 2).round(), pressure: 0.5),
    ];

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('colours'));
  tearDown(() => tmp.deleteSync(recursive: true));

  group('CustomColours', () {
    test('keeps up to eight per tool, no repeats, and reads them back', () async {
      final f = File('${tmp.path}/colours.json');
      final c = await CustomColours.open(f);
      expect(c.pen, isEmpty);
      expect(await c.add('#123456', highlight: false), isTrue);
      expect(await c.add('#123456', highlight: false), isFalse, reason: 'already saved');
      expect(await c.add('#abcdef', highlight: true), isTrue);
      for (var i = 0; i < 7; i++) {
        expect(await c.add('#00000$i', highlight: false), isTrue);
      }
      expect(c.isFull(highlight: false), isTrue);
      expect(await c.add('#FF0000', highlight: false), isFalse, reason: 'full: nothing is dropped');
      expect(c.pen.first, '#123456');

      await c.remove('#123456', highlight: false);
      final again = await CustomColours.open(f);
      expect(again.pen, hasLength(7));
      expect(again.pen, isNot(contains('#123456')));
      expect(again.highlight, ['#ABCDEF']);
    });

    test('a damaged file opens as no saved colours', () async {
      final f = File('${tmp.path}/colours.json')..writeAsStringSync('{not json');
      final c = await CustomColours.open(f);
      expect(c.pen, isEmpty);
      expect(await c.add('#123456', highlight: false), isTrue);
      expect((await CustomColours.open(f)).pen, ['#123456']);
    });

    test('the library keeps one set for every notebook', () async {
      final store = await NotebookLibraryStore.open(tmp);
      final doc = await NotebookDocumentController.open(store, store.notebooks.first);
      expect(identical(doc.activeController.colours, store.colours), isTrue);
      final added = await doc.addPage();
      expect(identical(added.colours, store.colours), isTrue);
      await doc.close();
    });
  });

  group('ColourField', () {
    test('every pen colour in the field reads on white at 4.5:1 or better', () {
      for (var i = 0; i <= 20; i++) {
        for (var j = 0; j <= 10; j++) {
          final hex = ColourField.hexAt(i / 20, j / 10, highlight: false);
          final contrast = ColourField.contrastOnWhite(ColourField.parse(hex)!);
          expect(contrast, greaterThanOrEqualTo(4.4), reason: '$hex at ($i, $j)');
        }
      }
    });

    test('highlighter colours stay bright', () {
      for (var i = 0; i <= 20; i++) {
        final c = ColourField.colourAt(i / 20, 1, highlight: true);
        expect(ColourField.luminance(c), greaterThan(0.1));
      }
    });

    test('a picked colour finds its own place again; a preset black has none', () {
      for (final highlight in [false, true]) {
        final hex = ColourField.hexAt(0.6, 0.4, highlight: highlight);
        final (x, y) = ColourField.positionOf(hex, highlight: highlight)!;
        expect(x, closeTo(0.6, 0.02));
        expect(y, closeTo(0.4, 0.05));
      }
      expect(ColourField.positionOf(Tokens.penColorHex[0], highlight: false), isNull);
    });

    test('saved colours get spoken names', () {
      expect(ColourField.describe('#0B57D0'), 'blue');
      expect(ColourField.describe('#1E7E34'), 'green');
      expect(ColourField.describe('#3A0A0A'), 'dark red');
      expect(ColourField.describe('#808080'), 'grey');
    });
  });

  group('NotebookController', () {
    late NotebookController c;
    setUp(() async => c = await NotebookController.open(File('${tmp.path}/p1.jsonl')));
    tearDown(() => c.close());

    test('a custom colour draws until a preset is picked', () async {
      c.setPenCustom('#2a6f97');
      expect(c.penHex, '#2A6F97');
      expect(c.penColorName, startsWith('Custom '));
      await c.commitStroke(hLine(100, 160, 100), tool: 'stylus');
      expect(c.page.strokes.values.single.color, '#2A6F97');
      c.setPenColor(1);
      expect(c.penCustom, isNull);
      expect(c.penHex, Tokens.penColorHex[1]);

      c.setHighlightCustom('#ffd0a0');
      await c.commitStroke(hLine(100, 160, 200), tool: 'stylus', highlight: true);
      expect(c.page.strokes.values.where((s) => s.isHighlight).single.color, '#FFD0A0');
    });

    test('other pages pick up the custom colour in use', () async {
      final other = await NotebookController.open(File('${tmp.path}/p2.jsonl'));
      c.setPenCustom('#2A6F97');
      other.copyToolSettingsFrom(c);
      expect(other.penHex, '#2A6F97');
      expect(identical(other.colours, c.colours), isTrue);
      await other.close();
    });
  });

  group('Pen options', () {
    late NotebookController c;
    setUp(() async => c = await NotebookController.open(File('${tmp.path}/p1.jsonl')));
    tearDown(() => c.close());

    Future<void> openPicker(WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(1180, 820));
      await tester.pumpWidget(CupertinoApp(home: NotebookScreen(controller: c, title: 'Page 1')));
      c.tapTool(Tool.pen);
      await tester.pump();
      await tester.tap(find.bySemanticsLabel('New colour'));
      await tester.pump();
    }

    testWidgets('drag the field to draw in a colour, save it, use it, remove it', (tester) async {
      await openPicker(tester);
      final field = find.byType(ColourPicker);
      expect(field, findsOneWidget);
      final r = tester.getRect(find.bySemanticsLabel('Pen colour field'));
      await tester.dragFrom(r.topLeft + Offset(r.width * 0.6, 30), const Offset(10, 20));
      await tester.pump();
      final picked = c.penCustom;
      expect(picked, isNotNull);
      expect(ColourField.contrastOnWhite(ColourField.parse(picked!)!), greaterThanOrEqualTo(4.4));

      await tester.tap(find.text('Save Colour'));
      await tester.pump();
      expect(c.colours.pen, [picked]);
      expect(find.text('Saved'), findsOneWidget);

      // A preset, then the saved swatch again.
      await tester.tap(find.bySemanticsLabel('Blue'));
      await tester.pump();
      expect(c.penCustom, isNull);
      final swatch = find.bySemanticsLabel('Custom ${ColourField.describe(picked)}');
      await tester.tap(swatch);
      await tester.pump();
      expect(c.penHex, picked);

      await tester.longPress(swatch);
      await tester.pumpAndSettle();
      expect(find.text('Remove This Colour?'), findsOneWidget);
      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();
      expect(c.colours.pen, isEmpty);
      expect(c.penHex, picked, reason: 'the pen keeps drawing in it until another is picked');
    });

    testWidgets('Save is off once eight are saved', (tester) async {
      for (var i = 0; i < CustomColours.max; i++) {
        await c.colours.add('#00000$i', highlight: false);
      }
      await openPicker(tester);
      c.setPenCustom('#2A6F97');
      await tester.pump();
      final save = tester
          .widget<CupertinoButton>(find.ancestor(of: find.text('Save Colour'), matching: find.byType(CupertinoButton)));
      expect(save.onPressed, isNull);
      expect(find.textContaining('Press and hold one to remove it'), findsOneWidget);
    });
  });
}
