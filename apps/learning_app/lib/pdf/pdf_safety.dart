import 'dart:convert';
import 'dart:typed_data';

/// Security caps and active-content blocklist for local PDF worksheet import (S01).
class PdfThreatPolicy {
  PdfThreatPolicy._();

  static const int maxFileBytes = 20 * 1024 * 1024;
  static const int maxPages = 50;
  static const int maxRenderPixels = 1536;
  static const double maxAspectRatio = 5.0;

  static const List<String> forbiddenTokens = [
    '/JavaScript',
    '/JS',
    '/Launch',
    '/RichMedia',
    '/EmbeddedFile',
  ];
}

enum PdfRejectionCode {
  empty,
  tooLarge,
  invalidHeader,
  unsafeActiveContent,
  tooManyPages,
  encrypted,
  invalidPage,
}

class PdfValidationResult {
  const PdfValidationResult.ok()
      : ok = true,
        code = null,
        message = null;

  const PdfValidationResult.reject(this.code, this.message) : ok = false;

  final bool ok;
  final PdfRejectionCode? code;
  final String? message;
}

bool _isPdfDelimiter(int byte) =>
    byte <= 0x20 ||
    byte == 0x2F || // /
    byte == 0x28 || // (
    byte == 0x29 || // )
    byte == 0x3C || // <
    byte == 0x3E || // >
    byte == 0x5B || // [
    byte == 0x5D || // ]
    byte == 0x7B || // {
    byte == 0x7D; // }

/// Validates raw PDF bytes before rendering: enforces non-empty, <= 20 MB,
/// `%PDF-` header, and absence of active/embedded content tokens (`/JavaScript`,
/// `/JS`, `/Launch`, `/RichMedia`, `/EmbeddedFile`) delimited as PDF names.
PdfValidationResult validatePdfBytes(Uint8List bytes) {
  if (bytes.isEmpty) {
    return const PdfValidationResult.reject(
      PdfRejectionCode.empty,
      'That PDF file is empty.',
    );
  }
  if (bytes.length > PdfThreatPolicy.maxFileBytes) {
    return const PdfValidationResult.reject(
      PdfRejectionCode.tooLarge,
      'That PDF is larger than 20 MB.',
    );
  }
  if (bytes.length < 5 ||
      bytes[0] != 0x25 || // %
      bytes[1] != 0x50 || // P
      bytes[2] != 0x44 || // D
      bytes[3] != 0x46 || // F
      bytes[4] != 0x2D) {
    return const PdfValidationResult.reject(
      PdfRejectionCode.invalidHeader,
      'That file does not look like a valid PDF.',
    );
  }

  final text = latin1.decode(bytes, allowInvalid: true);
  for (final token in PdfThreatPolicy.forbiddenTokens) {
    var start = 0;
    while (true) {
      final idx = text.indexOf(token, start);
      if (idx < 0) break;
      final after = idx + token.length;
      if (after >= text.length || _isPdfDelimiter(text.codeUnitAt(after))) {
        return const PdfValidationResult.reject(
          PdfRejectionCode.unsafeActiveContent,
          'This PDF contains scripts, launch actions, or embedded files and cannot be opened.',
        );
      }
      start = after;
    }
  }
  return const PdfValidationResult.ok();
}

/// Normalized crop rectangle in top-left image coordinates (`0.0..1.0`).
class NormalizedCropRect {
  const NormalizedCropRect._(this.x, this.y, this.w, this.h);

  factory NormalizedCropRect({
    required double x,
    required double y,
    required double w,
    required double h,
  }) {
    final nx = x.clamp(0.0, 0.95).toDouble();
    final ny = y.clamp(0.0, 0.95).toDouble();
    final nw = w.clamp(0.05, 1.0 - nx).toDouble();
    final nh = h.clamp(0.05, 1.0 - ny).toDouble();
    return NormalizedCropRect._(nx, ny, nw, nh);
  }

  static const full = NormalizedCropRect._(0.0, 0.0, 1.0, 1.0);
  static const topHalf = NormalizedCropRect._(0.0, 0.0, 1.0, 0.5);
  static const bottomHalf = NormalizedCropRect._(0.0, 0.5, 1.0, 0.5);

  final double x;
  final double y;
  final double w;
  final double h;

  List<double> toList() => [x, y, w, h];
}
