import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/design/tokens.dart';
import 'package:learning_app/notebook/notebook_controller.dart';
import 'package:learning_app/notebook/notebook_prefs.dart';
import 'package:learning_app/notebook/notebook_screen.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('favourites'));
  tearDown(() => tmp.deleteSync(recursive: true));

  test('favourites are saved in settings, at most six, no repeats, and read back', () async {
    final f = File('${tmp.path}/settings.json');
    final prefs = await NotebookPrefs.open(f);
    const blue = PenFavourite(highlight: false, hex: '#0B57D0', width: 2.4);
    expect(await prefs.addFavourite(blue), isTrue);
    expect(await prefs.addFavourite(const PenFavourite(highlight: false, hex: '#0B57D0', width: 2.41)), isFalse,
        reason: 'the same set-up to a tenth of a point');
    for (var i = 0; i < 5; i++) {
      expect(await prefs.addFavourite(PenFavourite(highlight: true, hex: '#FFE04$i', width: 18)), isTrue);
    }
    expect(await prefs.addFavourite(const PenFavourite(highlight: false, hex: '#C5221F', width: 4)), isFalse,
        reason: 'full: nothing is dropped');
    await prefs.removeFavourite(blue);

    final again = await NotebookPrefs.open(f);
    expect(again.favourites, hasLength(5));
    expect(again.favourites.first.highlight, isTrue);
    expect(again.toolPlace, ToolPlace.topLeft, reason: 'other settings keep their defaults');
  });

  test('using a favourite picks its tool, colour and the nearest quick size', () async {
    final c = await NotebookController.open(File('${tmp.path}/p1.jsonl'));
    c.useFavourite(const PenFavourite(highlight: false, hex: '#2A6F97', width: 3.6));
    expect(c.tool, Tool.pen);
    expect(c.penHex, '#2A6F97', reason: 'a colour outside the presets draws as a custom one');
    expect(c.penSize, 2);
    expect(c.penWidth, 3.6);

    c.useFavourite(PenFavourite(highlight: true, hex: Tokens.highlightColorHex[2], width: 12));
    expect(c.tool, Tool.highlighter);
    expect(c.highlightColor, 2);
    expect(c.highlightCustom, isNull);
    expect(c.highlightSize, 0);
    expect(c.isCurrentSetup(PenFavourite(highlight: true, hex: Tokens.highlightColorHex[2], width: 12)), isTrue);
    await c.close();
  });

  testWidgets('save the pen in use, change it, then one tap brings it back', (tester) async {
    final c = await tester.runAsync(() => NotebookController.open(File('${tmp.path}/p1.jsonl')));
    addTearDown(() => tester.runAsync(c!.close));
    await tester.binding.setSurfaceSize(const Size(1180, 820));
    await tester.pumpWidget(CupertinoApp(home: NotebookScreen(controller: c!, title: 'Page 1')));
    c.tapTool(Tool.pen);
    await tester.pump();
    expect(find.text('Save this pen'), findsOneWidget);

    c.setPenColor(2);
    c.setPenSize(2);
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('Add to Favourites'));
    await tester.pump();
    expect(c.prefs.favourites, hasLength(1));
    expect(find.bySemanticsLabel('Add to Favourites'), findsNothing, reason: 'already saved');

    await tester.tap(find.bySemanticsLabel('Blue'));
    await tester.tap(find.bySemanticsLabel('Fine'));
    await tester.pump();
    final fav = find.bySemanticsLabel('Favourite: Pen, Red, 4.0 pt');
    expect(fav, findsOneWidget);
    await tester.tap(fav);
    await tester.pump();
    expect(c.penHex, Tokens.penColorHex[2]);
    expect(c.penSize, 2);

    // A highlighter favourite in the pen's options switches tool, and the options follow.
    await c.prefs.addFavourite(PenFavourite(highlight: true, hex: Tokens.highlightColorHex[0], width: 18));
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('Favourite: Highlighter, Yellow, 18.0 pt'));
    await tester.pump();
    expect(c.tool, Tool.highlighter);
    expect(c.optionsFor, Tool.highlighter);

    // Press and hold removes it.
    await tester.longPress(find.bySemanticsLabel('Favourite: Pen, Red, 4.0 pt'));
    await tester.pumpAndSettle();
    expect(find.text('Remove This Favourite?'), findsOneWidget);
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(c.prefs.favourites, hasLength(1));
  });
}
