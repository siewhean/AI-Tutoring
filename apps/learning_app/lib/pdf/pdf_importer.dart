import 'package:flutter/services.dart';

import 'pdf_safety.dart';

class PickedPdf {
  const PickedPdf({
    required this.path,
    required this.title,
    required this.pageCount,
  });

  final String path;
  final String title;
  final int pageCount;
}

class PdfImportException implements Exception {
  const PdfImportException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'PdfImportException($code: $message)';
}

abstract interface class PdfImporter {
  Future<PickedPdf?> pickPdf();

  Future<Uint8List> renderPage({
    required String path,
    required int pageIndex,
    int maxPixels = PdfThreatPolicy.maxRenderPixels,
    NormalizedCropRect? crop,
  });

  Future<void> cleanup(String path);
}

/// Native iOS `PDFKit` importer over `com.siewhean.ainotebook/pdf`.
class IosPdfImporter implements PdfImporter {
  IosPdfImporter({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel('com.siewhean.ainotebook/pdf');

  final MethodChannel _channel;

  @override
  Future<PickedPdf?> pickPdf() async {
    try {
      final raw = await _channel.invokeMapMethod<String, Object?>('pickPdf');
      if (raw == null) return null;
      return PickedPdf(
        path: raw['path'] as String,
        title: (raw['title'] as String?) ?? 'Worksheet.pdf',
        pageCount: (raw['pageCount'] as num).toInt(),
      );
    } on PlatformException catch (e) {
      throw PdfImportException(e.code, e.message ?? 'Could not open PDF.');
    }
  }

  @override
  Future<Uint8List> renderPage({
    required String path,
    required int pageIndex,
    int maxPixels = PdfThreatPolicy.maxRenderPixels,
    NormalizedCropRect? crop,
  }) async {
    try {
      final bytes = await _channel.invokeMethod<Uint8List>('renderPage', {
        'path': path,
        'pageIndex': pageIndex,
        'maxPixels': maxPixels.clamp(64, PdfThreatPolicy.maxRenderPixels),
        if (crop != null) 'crop': crop.toList(),
      });
      if (bytes == null || bytes.isEmpty) {
        throw const PdfImportException('pdf_render', 'Could not render PDF page.');
      }
      return bytes;
    } on PlatformException catch (e) {
      throw PdfImportException(e.code, e.message ?? 'Could not render PDF page.');
    }
  }

  @override
  Future<void> cleanup(String path) async {
    try {
      await _channel.invokeMethod<void>('cleanup', {'path': path});
    } on PlatformException {
      // Best-effort temporary file cleanup.
    }
  }
}
