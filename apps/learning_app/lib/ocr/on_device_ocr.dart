import 'package:flutter/services.dart';
import 'package:universal_ink/universal_ink.dart';

import '../tutor/turn_outcome.dart';

/// Native or test single-line recognizer. Returns null when unavailable
/// (for example on non-iOS platforms or when the native plugin is absent)
/// so callers fall back to server-side vision.
abstract interface class OnDeviceLineRecognizer {
  Future<String?> recognizeLine(
    Uint8List pngBytes, {
    required int variant,
    List<List<List<double>>>? strokes,
    double? lineHeight,
  });
}

/// Calls iOS `VisionOcrPlugin.swift` via [MethodChannel] (CoreML stroke recognizer
/// when `MathLineOCR.mlmodelc` is installed + Apple Vision `VNRecognizeTextRequest`).
class AppleVisionLineRecognizer implements OnDeviceLineRecognizer {
  AppleVisionLineRecognizer({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel('com.siewhean.ainotebook/vision_ocr');

  final MethodChannel _channel;

  @override
  Future<String?> recognizeLine(
    Uint8List pngBytes, {
    required int variant,
    List<List<List<double>>>? strokes,
    double? lineHeight,
  }) async {
    try {
      final res = await _channel.invokeMethod<String>('recognizeLine', {
        'png': pngBytes,
        'variant': variant,
        if (strokes != null) 'strokes': strokes,
        if (lineHeight != null) 'lineHeight': lineHeight,
      });
      return res;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// Reports whether `MathLineOCR.mlmodelc` is loaded on-device for pass 0.
  Future<Map<String, Object?>?> modelStatus() async {
    try {
      final res = await _channel.invokeMapMethod<String, Object?>('modelStatus');
      return res;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }
}

/// Normalises Apple Vision OCR output into plain ASCII algebra text.
String normalizeMathOcr(String raw) {
  var s = raw.trim();
  if (s.isEmpty) return '';
  s = s
      .replaceAll('\u2212', '-') // minus sign −
      .replaceAll('\u2013', '-') // en dash –
      .replaceAll('\u2014', '-') // em dash —
      .replaceAll('\u2012', '-') // figure dash ‒
      .replaceAll('\uFF0B', '+') // fullwidth ＋
      .replaceAll('\uFF1D', '=') // fullwidth ＝
      .replaceAll('\uFF08', '(') // fullwidth （
      .replaceAll('\uFF09', ')') // fullwidth ）
      .replaceAll('\u00B7', '*'); // middle dot ·
  // Replace multiplication crosses (× / ✕) with 'x' when used as a variable
  // or '*' when clearly between two operands.
  final buf = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    final ch = s[i];
    if (ch == '\u00D7' || ch == '\u2715') {
      final after = _nextNonSpace(s, i + 1);
      final asVar = after == null || after == '+' || after == '-' || after == '=' || after == ')';
      buf.write(asVar ? 'x' : '*');
    } else {
      buf.write(ch);
    }
  }
  return buf.toString().toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();
}

String? _nextNonSpace(String s, int start) {
  for (var i = start; i < s.length; i++) {
    if (s[i] != ' ' && s[i] != '\t') return s[i];
  }
  return null;
}

/// Canonical comparison key for checking whether two OCR passes agree.
String canonicalMathKey(String normalized) => normalized.replaceAll(RegExp(r'\s+'), '').toLowerCase();

final RegExp _allowedEquationChars = RegExp(r'^[0-9a-z+\-*=()\s]+$');

/// True when [normalized] looks like a single-line equation within the
/// 120-character confirmed-line limit.
bool isPlausibleEquation(String normalized) {
  if (normalized.length < 3 || normalized.length > 120) return false;
  if (!_allowedEquationChars.hasMatch(normalized)) return false;
  final eq = normalized.indexOf('=');
  if (eq <= 0 || eq == normalized.length - 1) return false;
  if (normalized.indexOf('=', eq + 1) != -1) return false;
  if (normalized.substring(0, eq).trim().isEmpty || normalized.substring(eq + 1).trim().isEmpty) return false;
  var depth = 0;
  for (var i = 0; i < normalized.length; i++) {
    final c = normalized[i];
    if (c == '(') depth++;
    if (c == ')') {
      depth--;
      if (depth < 0) return false;
    }
  }
  return depth == 0;
}

typedef OcrLineDiagnostic = ({String? pass0, String? pass1});

sealed class OnDeviceReadResult {
  const OnDeviceReadResult();
}

class OnDeviceAgreed extends OnDeviceReadResult {
  const OnDeviceAgreed(this.readings, {this.diagnostics = const {}});
  final Map<String, String> readings;
  final Map<String, OcrLineDiagnostic> diagnostics;
}

class OnDeviceNeedsClarify extends OnDeviceReadResult {
  const OnDeviceNeedsClarify(this.lines, {this.diagnostics = const {}});
  final List<ClarifyLine> lines;
  final Map<String, OcrLineDiagnostic> diagnostics;
}

class OnDeviceUnavailable extends OnDeviceReadResult {
  const OnDeviceUnavailable();
}

/// Performs two-pass on-device OCR on each unconfirmed line of [plan].
///
/// Work-line disagreements (`L2`, `L3`, ...) always return an empty candidate
/// list so an OCR misread can never surface a protected answer (D01).
class OnDeviceCropReader {
  const OnDeviceCropReader(this.recognizer);

  final OnDeviceLineRecognizer recognizer;

  Future<OnDeviceReadResult> readLines(
    SemanticNotebook notebook,
    CropPlan plan, {
    Set<String> alreadyConfirmed = const {},
  }) async {
    final agreed = <String, String>{};
    final clarify = <ClarifyLine>[];
    final diagnostics = <String, OcrLineDiagnostic>{};

    for (final entry in plan.labels.entries) {
      final label = entry.key;
      if (alreadyConfirmed.contains(label)) continue;
      final objectId = entry.value;
      final obj = notebook.byId(objectId);
      if (obj is! LineObject || !obj.isLive) {
        return const OnDeviceUnavailable();
      }

      final b = obj.bounds;
      final normalizedStrokes = <List<List<double>>>[
        for (final sid in obj.strokeIds)
          if (notebook.page.strokes[sid]?.layer == InkLayer.studentInk)
            [
              for (final p in notebook.page.strokes[sid]!.points) [p.x - b.x0, p.y - b.y0],
            ],
      ];

      final singlePlan = CropPlan({'L1': objectId}, obj.bounds, 2.0);
      final singlePlanHi = CropPlan({'L1': objectId}, obj.bounds, 3.0);
      final png0 = await CropRenderer(notebook, paddingPx: 12).renderPng(singlePlan, marginLabels: false);
      final png1 = await CropRenderer(notebook, paddingPx: 28).renderPng(singlePlanHi, marginLabels: false);

      final raw0 = await recognizer.recognizeLine(
        png0,
        variant: 0,
        strokes: normalizedStrokes,
        lineHeight: b.height,
      );
      final raw1 = await recognizer.recognizeLine(
        png1,
        variant: 1,
        strokes: normalizedStrokes,
        lineHeight: b.height,
      );
      if (raw0 == null || raw1 == null) return const OnDeviceUnavailable();

      final n0 = normalizeMathOcr(raw0);
      final n1 = normalizeMathOcr(raw1);
      diagnostics[label] = (
        pass0: n0.isEmpty ? null : n0,
        pass1: n1.isEmpty ? null : n1,
      );
      final p0 = isPlausibleEquation(n0);
      final p1 = isPlausibleEquation(n1);

      if (p0 && p1 && canonicalMathKey(n0) == canonicalMathKey(n1)) {
        agreed[label] = n0;
      } else {
        // D01: never surface unverified OCR candidates on work lines (L2+).
        final candidates = label == 'L1'
            ? <String>{if (p0) n0, if (p1) n1}.toList()
            : const <String>[];
        clarify.add((label: label, candidates: candidates, problem: 'unsure'));
      }
    }

    if (clarify.isNotEmpty) return OnDeviceNeedsClarify(clarify, diagnostics: diagnostics);
    return OnDeviceAgreed(agreed, diagnostics: diagnostics);
  }
}
