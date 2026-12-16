import 'dart:io';
import 'dart:typed_data';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/notebook/notebook_controller.dart';
import 'package:learning_app/notebook/notebook_screen.dart';
import 'package:learning_app/notebook/page_export.dart';
import 'package:learning_app/notebook/text_layer.dart';
import 'package:universal_ink/universal_ink.dart';

import 'pictures.dart';

class _FakeOutput implements PdfOutput {
  final List<(Uint8List, String)> shared = [], printed = [];
  @override
  Future<void> share(Uint8List pdf, String fileName, {Rect? from}) async => shared.add((pdf, fileName));
  @override
  Future<void> print(Uint8List pdf, String name) async => printed.add((pdf, name));
}

int _pageCount(Uint8List pdf) => RegExp(r'/Type\s*/Page(?![s\w])').allMatches(String.fromCharCodes(pdf)).length;

void main() {
  late Directory tmp;
  late NotebookController c;
  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('export');
    c = await NotebookController.open(File('${tmp.path}/p1.jsonl'));
  });
  tearDown(() async {
    await c.close();
    tmp.deleteSync(recursive: true);
  });

  test('a page renders with its photo, ink and typed notes, and no selection marks', () async {
    final ph = await c.insertPhoto(await picture(100, 100), area: const Rect.fromLTWH(400, 600, 300, 300));
    await c.commitStroke(const [InkPoint(100, 100, 0), InkPoint(300, 100, 16)], tool: 'stylus');
    await c.putText(const TextBox(id: 't', at: Offset(100, 300), text: 'x = 5'));
    c.select(c.page.strokes.keys.toSet());

    final img = await PageExport.render(c, scale: 1);
    final data = (await img.toByteData())!;
    Color px(double x, double y) {
      final i = (y.round() * img.width + x.round()) * 4;
      return Color.fromARGB(data.getUint8(i + 3), data.getUint8(i), data.getUint8(i + 1), data.getUint8(i + 2));
    }

    expect(img.width, 768);
    expect(px(ph.frame.center.dx, ph.frame.center.dy), const Color(0xFF3366CC), reason: 'the photo');
    expect(px(200, 100).computeLuminance(), lessThan(0.2), reason: 'the stroke');
    expect(px(50, 50), const Color(0xFFFFFFFF), reason: 'paper');
    var typed = false;
    for (var x = 100.0; x < 160 && !typed; x++) {
      for (var y = 300.0; y < 330 && !typed; y++) {
        typed = px(x, y).computeLuminance() < 0.3;
      }
    }
    expect(typed, isTrue, reason: 'the typed note');
    // The dashed selection box would sit 1-6 units outside the stroke's ends; nothing there.
    expect(px(96, 100 - 8), const Color(0xFFFFFFFF));
    img.dispose();
  });

  test('pages become one PDF, a page each', () async {
    final other = await NotebookController.open(File('${tmp.path}/p2.jsonl'), pageId: 'p2');
    final pdf = await PageExport.pdf([c, other], title: 'Linear Equations');
    await other.close();
    expect(String.fromCharCodes(pdf.take(5)), '%PDF-');
    expect(_pageCount(pdf), 2);
    expect(PageExport.fileName('Linear: Equations'), 'Linear  Equations.pdf');
    expect(PageExport.fileName('  '), 'Notebook.pdf');
  });

  testWidgets('More, Export PDF hands the page to the share sheet; Print to the print dialog', (tester) async {
    final out = _FakeOutput();
    await tester.binding.setSurfaceSize(const Size(1024, 1366));
    await tester.pumpWidget(CupertinoApp(home: NotebookScreen(controller: c, title: 'Page 1', pdfOutput: out)));
    for (final (item, sent) in [('Export PDF', out.shared), ('Print', out.printed)]) {
      await tester.tap(find.bySemanticsLabel('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(item));
      await tester.pump();
      for (var i = 0; i < 200 && sent.isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump(const Duration(milliseconds: 10));
      }
      await tester.pumpAndSettle();
      expect(sent, hasLength(1), reason: item);
      expect(_pageCount(sent.single.$1), 1);
    }
    expect(out.shared.single.$2, 'Page 1.pdf');
    expect(out.printed.single.$2, 'Page 1');
  });
}
