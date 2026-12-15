import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:universal_ink/universal_ink.dart' show PageLog;

import '../design/tokens.dart';
import 'notebook_controller.dart';
import 'page_painters.dart';
import 'paper.dart';
import 'text_boxes.dart';

/// Notebook pages as a PDF: each page drawn as the student sees it (paper, photos, ink,
/// highlights and typed notes; no selection or tool marks), in the light appearance.
abstract final class PageExport {
  /// Pixels per page unit. A page is 768 units wide, so 2.5 gives about 280 dots per inch on
  /// A4: sharp in print, and a page of handwriting stays a few hundred kilobytes.
  static const double scale = 2.5;

  /// A4 width; the height keeps the page's 3:4 shape.
  static const double pdfWidth = 595.28;

  /// [c]'s page as a picture, [scale] pixels per page unit.
  /// [withText] false leaves typed notes out (search reads those as text, not as a picture).
  static Future<ui.Image> render(NotebookController c, {double scale = scale, bool withText = true}) {
    final size = Size(Tokens.pageWidth * scale, Tokens.pageHeight * scale);
    final rec = ui.PictureRecorder();
    final canvas = Canvas(rec);
    CommittedInkPainter(
      page: c.page,
      revision: c.revision,
      paper: Tokens.paperLight,
      rule: Tokens.ruleLight,
      paperStyle: c.paper,
      eraseVersion: 0,
      lines: null,
      region: null,
      showTutorInk: c.showTutorInk,
      backgroundImage: c.backgroundImage,
      backgroundVersion: c.backgroundVersion,
      photos: c.photos.photos,
      photoImage: c.photos.image,
    ).paint(canvas, size);
    final t = PageTransform.fit(size);
    for (final b in withText ? c.text.boxes : c.text.boxes.take(0)) {
      final tp = TextPainter(
          text: TextSpan(text: b.text, style: TextBoxes.style(b, t.scale)), textDirection: TextDirection.ltr)
        ..layout(maxWidth: b.width * t.scale);
      tp.paint(canvas, t.toScreen(b.at.dx, b.at.dy));
      tp.dispose();
    }
    return rec.endRecording().toImage(size.width.round(), size.height.round());
  }

  /// Only the pictures (the imported document and photos) inside [area] (page units), on
  /// plain white, as a PNG: what the iPad reads printed text from. No ink, notes or rules.
  static Future<Uint8List> renderPictures(NotebookController c, Rect area, {double scale = 3}) async {
    final page = const Rect.fromLTWH(0, 0, Tokens.pageWidth, Tokens.pageHeight).intersect(area);
    final size = Size(Tokens.pageWidth * scale, Tokens.pageHeight * scale);
    final rec = ui.PictureRecorder();
    final canvas = Canvas(rec)..translate(-page.left * scale, -page.top * scale);
    CommittedInkPainter(
      page: PageLog(pageId: c.page.pageId, width: Tokens.pageWidth, height: Tokens.pageHeight),
      revision: 0,
      paper: Tokens.paperLight,
      rule: Tokens.ruleLight,
      paperStyle: PaperStyle.blank,
      eraseVersion: 0,
      lines: null,
      region: null,
      backgroundImage: c.backgroundImage,
      backgroundVersion: c.backgroundVersion,
      photos: c.photos.photos,
      photoImage: c.photos.image,
    ).paint(canvas, size);
    final img = await rec
        .endRecording()
        .toImage(math.max(1, (page.width * scale).round()), math.max(1, (page.height * scale).round()));
    final data = await img.toByteData(format: ui.ImageByteFormat.png);
    img.dispose();
    return data!.buffer.asUint8List();
  }

  /// [pages] as one PDF, a page each.
  static Future<Uint8List> pdf(List<NotebookController> pages, {required String title}) async {
    final doc = pw.Document(title: title, creator: 'AI Notebook');
    const format = PdfPageFormat(pdfWidth, pdfWidth * Tokens.pageHeight / Tokens.pageWidth);
    for (final c in pages) {
      final img = await render(c);
      final data = await img.toByteData(format: ui.ImageByteFormat.png);
      img.dispose();
      final png = pw.MemoryImage(data!.buffer.asUint8List());
      doc.addPage(pw.Page(
        pageFormat: format,
        margin: pw.EdgeInsets.zero,
        build: (_) => pw.Image(png, fit: pw.BoxFit.fill),
      ));
    }
    return doc.save();
  }

  /// A file name from the notebook's title: "Linear Equations.pdf".
  static String fileName(String title) {
    final clean = title.replaceAll(RegExp(r'[\\/:*?"<>|]'), ' ').trim();
    return '${clean.isEmpty ? 'Notebook' : clean}.pdf';
  }
}

/// Where a finished PDF goes: the share sheet (Files, AirDrop, Mail, Save to Books) or the
/// print dialog.
abstract interface class PdfOutput {
  Future<void> share(Uint8List pdf, String fileName, {Rect? from});
  Future<void> print(Uint8List pdf, String name);
}

/// The iPad's own share sheet and print dialog.
class SystemPdfOutput implements PdfOutput {
  const SystemPdfOutput();

  @override
  Future<void> share(Uint8List pdf, String fileName, {Rect? from}) =>
      Printing.sharePdf(bytes: pdf, filename: fileName, bounds: from);

  @override
  Future<void> print(Uint8List pdf, String name) => Printing.layoutPdf(onLayout: (_) async => pdf, name: name);
}
