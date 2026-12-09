import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/design/tokens.dart';
import 'package:learning_app/notebook/notebook_controller.dart';
import 'package:learning_app/notebook/notebook_screen.dart';
import 'package:learning_app/pdf/pdf_crop_sheet.dart';
import 'package:learning_app/pdf/pdf_importer.dart';
import 'package:learning_app/pdf/pdf_safety.dart';

// 1x1 white PNG
final _tinyPng = base64.decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

class _FakePdfImporter implements PdfImporter {
  _FakePdfImporter({this.pickResult, this.pickError});

  PickedPdf? pickResult;
  PdfImportException? pickError;
  final List<NormalizedCropRect?> renderedCrops = [];
  final List<String> cleanedPaths = [];

  @override
  Future<PickedPdf?> pickPdf() async {
    if (pickError != null) throw pickError!;
    return pickResult;
  }

  @override
  Future<Uint8List> renderPage({
    required String path,
    required int pageIndex,
    int maxPixels = PdfThreatPolicy.maxRenderPixels,
    NormalizedCropRect? crop,
  }) async {
    renderedCrops.add(crop);
    return _tinyPng;
  }

  @override
  Future<void> cleanup(String path) async {
    cleanedPaths.add(path);
  }
}

void main() {
  group('PDF threat validation (S01)', () {
    test('accepts clean %PDF- bytes', () {
      final res = validatePdfBytes(Uint8List.fromList(utf8.encode('%PDF-1.4\n1 0 obj << /Type /Catalog >> endobj\n%%EOF')));
      expect(res.ok, isTrue);
    });

    test('rejects empty, oversized, and non-PDF headers', () {
      expect(validatePdfBytes(Uint8List(0)).code, PdfRejectionCode.empty);
      expect(validatePdfBytes(Uint8List(PdfThreatPolicy.maxFileBytes + 1)).code, PdfRejectionCode.tooLarge);
      expect(validatePdfBytes(Uint8List.fromList(utf8.encode('NOT A PDF'))).code, PdfRejectionCode.invalidHeader);
    });

    test('rejects active/embedded PDF tokens and allows benign /JSomething names', () {
      for (final tok in ['/JavaScript', '/JS', '/Launch', '/RichMedia', '/EmbeddedFile']) {
        final bad = utf8.encode('%PDF-1.4\n1 0 obj << $tok (alert(1)) >> endobj');
        final res = validatePdfBytes(Uint8List.fromList(bad));
        expect(res.ok, isFalse, reason: 'Should reject $tok');
        expect(res.code, PdfRejectionCode.unsafeActiveContent);
      }
      final benign = utf8.encode('%PDF-1.4\n1 0 obj << /JSomething 123 >> endobj');
      expect(validatePdfBytes(Uint8List.fromList(benign)).ok, isTrue);
    });
  });

  group('Notebook background & PdfCropSheet (N03)', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('pdf_nb_test'));
    tearDown(() => tmp.deleteSync(recursive: true));

    test('setBackgroundPng and clearBackground persist without changing ink revision or lines', () async {
      final f = File('${tmp.path}/p1.jsonl');
      final c = await NotebookController.open(f);
      expect(c.hasBackground, isFalse);

      await c.setBackgroundPng(_tinyPng);
      expect(c.hasBackground, isTrue);
      expect(c.revision, 0);
      expect(c.lines.liveLines(), isEmpty);
      expect(File('${tmp.path}/p1.bg.png').existsSync(), isTrue);
      await c.close();
      c.dispose();

      final reopened = await NotebookController.open(f);
      expect(reopened.hasBackground, isTrue);
      await reopened.clearBackground();
      expect(reopened.hasBackground, isFalse);
      expect(File('${tmp.path}/p1.bg.png').existsSync(), isFalse);
      await reopened.close();
      reopened.dispose();
    });

    testWidgets('PdfCropSheet supports page nav, presets, and 44pt buttons', (tester) async {
      final importer = _FakePdfImporter();
      Uint8List? imported;
      await tester.pumpWidget(CupertinoApp(
        home: CupertinoPageScaffold(
          child: Center(
            child: PdfCropSheet(
              pdf: const PickedPdf(path: '/tmp/ws.pdf', title: 'Algebra Worksheet.pdf', pageCount: 2),
              importer: importer,
              onImport: (b) => imported = b,
              onCancel: () {},
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.text('Page 1 of 2'), findsOneWidget);
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      expect(find.text('Page 2 of 2'), findsOneWidget);

      await tester.tap(find.text('Top Half'));
      await tester.pump();
      expect(tester.getSize(find.widgetWithText(CupertinoButton, 'Import to Page')).height,
          greaterThanOrEqualTo(Tokens.minTarget));

      await tester.tap(find.text('Import to Page'));
      await tester.pumpAndSettle();
      expect(imported, _tinyPng);
      expect(importer.renderedCrops.last?.h, closeTo(0.5, 0.001));
    });

    testWidgets('NotebookScreen More imports worksheet, cleans temp PDF, and removes background', (tester) async {
      final c = (await tester.runAsync(() => NotebookController.open(File('${tmp.path}/p1.jsonl'))))!;
      addTearDown(() async {
        await tester.runAsync(c.close);
        c.dispose();
      });

      final importer = _FakePdfImporter(
        pickResult: const PickedPdf(path: '/tmp/picked-1.pdf', title: 'HW1.pdf', pageCount: 1),
      );
      await tester.pumpWidget(CupertinoApp(
        home: NotebookScreen(controller: c, title: 'Page 1', pdfImporter: importer),
      ));
      await tester.pump();

      await tester.tap(find.bySemanticsLabel('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Import PDF Worksheet'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Import to Page'));
      await tester.pumpAndSettle();
      for (var i = 0; i < 25 && !c.hasBackground; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pumpAndSettle();
      }

      expect(c.hasBackground, isTrue);
      expect(importer.cleanedPaths, ['/tmp/picked-1.pdf']);

      await tester.tap(find.bySemanticsLabel('More'));
      await tester.pumpAndSettle();
      expect(find.text('Remove Worksheet Background'), findsOneWidget);
      await tester.tap(find.text('Remove Worksheet Background'));
      await tester.pumpAndSettle();
      for (var i = 0; i < 25 && c.hasBackground; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pumpAndSettle();
      }
      expect(c.hasBackground, isFalse);
    });

    testWidgets('NotebookScreen displays threat dialog when PDF is rejected', (tester) async {
      final c = (await tester.runAsync(() => NotebookController.open(File('${tmp.path}/p1.jsonl'))))!;
      addTearDown(() async {
        await tester.runAsync(c.close);
        c.dispose();
      });

      final importer = _FakePdfImporter(
        pickError: const PdfImportException(
          'pdf_unsafe_content',
          'This PDF contains scripts, launch actions, or embedded files and cannot be opened.',
        ),
      );
      await tester.pumpWidget(CupertinoApp(
        home: NotebookScreen(controller: c, title: 'Page 1', pdfImporter: importer),
      ));
      await tester.pump();

      await tester.tap(find.bySemanticsLabel('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Import PDF Worksheet'));
      await tester.pumpAndSettle();

      expect(find.text('PDF Could Not Be Opened'), findsOneWidget);
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(c.hasBackground, isFalse);
    });
  });
}
