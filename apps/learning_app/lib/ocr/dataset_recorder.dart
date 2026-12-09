import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:universal_ink/universal_ink.dart';

/// How the ground-truth label for a recorded handwriting line was obtained.
enum CaptureSource {
  ocrAgreed('ocr_agreed'),
  clarifyConfirmed('clarify_confirmed'),
  clarifyCorrected('clarify_corrected');

  const CaptureSource(this.wire);
  final String wire;
}

/// Local opt-in handwriting data flywheel (Phase B).
///
/// When enabled by an adult reviewer, records ground-truth labelled lines as:
/// * normalized online stroke trajectories (`strokes` relative to `(x0, y0, t0)`),
/// * single-line greyscale student-ink-only PNGs (`crops/<sample_id>.png`), and
/// * Apple Vision OCR pass readings (`ocr_pass0`, `ocr_pass1`) for confusion analysis.
///
/// AI strokes (`ai_teaching` / `ai_mark`) are never recorded.
class HandwritingDatasetRecorder extends ChangeNotifier {
  HandwritingDatasetRecorder(
    this.directory, {
    bool defaultEnabled = false,
    DateTime Function()? clock,
  })  : _defaultEnabled = defaultEnabled,
        _enabled = defaultEnabled,
        _clock = clock ?? DateTime.now;

  final Directory directory;
  final bool _defaultEnabled;
  final DateTime Function() _clock;

  bool _enabled;
  int _sampleCount = 0;
  int _counter = 0;
  final Map<String, ({String sampleId, String groundTruth})> _recordedByObject = {};

  bool get enabled => _enabled;
  int get sampleCount => _sampleCount;

  File get _prefsFile => File('${directory.path}/prefs.json');
  File get _samplesFile => File('${directory.path}/samples.jsonl');
  Directory get _cropsDir => Directory('${directory.path}/crops');

  /// Loads persisted opt-in preference and existing sample count.
  Future<void> load() async {
    _recordedByObject.clear();
    _sampleCount = 0;
    _enabled = _defaultEnabled;
    try {
      if (await _prefsFile.exists()) {
        final raw = jsonDecode(await _prefsFile.readAsString());
        if (raw is Map && raw['enabled'] is bool) {
          _enabled = raw['enabled'] as bool;
        }
      }
      if (await _samplesFile.exists()) {
        for (final line in await _samplesFile.readAsLines()) {
          if (line.trim().isEmpty) continue;
          try {
            final obj = jsonDecode(line);
            if (obj is Map) {
              _sampleCount++;
            }
          } on FormatException {
            // Skip torn trailing line safely.
          }
        }
      }
    } on Object {
      // Never block notebook startup on dataset metadata errors.
    }
    notifyListeners();
  }

  /// Persists the opt-in recording preference.
  Future<void> setEnabled(bool value) async {
    _enabled = value;
    try {
      await directory.create(recursive: true);
      await _prefsFile.writeAsString('${jsonEncode({'enabled': value})}\n', flush: true);
    } on Object {
      // Best-effort persistence.
    }
    notifyListeners();
  }

  /// Records one live student-ink line with its ground truth and OCR diagnostics.
  /// Returns the generated `sample_id`, or `null` if disabled or skipped.
  Future<String?> recordLine({
    required SemanticNotebook notebook,
    required String objectId,
    required String lineRole,
    required String groundTruth,
    required CaptureSource source,
    String? ocrPass0,
    String? ocrPass1,
  }) async {
    if (!_enabled) return null;
    final trimmed = groundTruth.trim();
    if (trimmed.isEmpty) return null;

    final obj = notebook.byId(objectId);
    if (obj is! LineObject || !obj.isLive) return null;

    final prev = _recordedByObject[objectId];
    if (prev != null && prev.groundTruth == trimmed && source != CaptureSource.clarifyCorrected) {
      return prev.sampleId;
    }

    final studentStrokes = <Stroke>[
      for (final sid in obj.strokeIds)
        if (notebook.page.strokes[sid]?.layer == InkLayer.studentInk) notebook.page.strokes[sid]!,
    ];
    if (studentStrokes.isEmpty) return null;

    final b = obj.bounds;
    final t0 = studentStrokes.map((s) => s.points.first.tMs).reduce(math.min);
    final serializedStrokes = <Map<String, Object?>>[
      for (final s in studentStrokes)
        {
          'width': _round2(s.width),
          'points': [
            for (final p in s.points)
              [
                _round2(p.x - b.x0),
                _round2(p.y - b.y0),
                p.tMs - t0,
                p.pressure == null ? null : _round3(p.pressure!),
              ],
          ],
        },
    ];

    final sampleId = 'hs-${_clock().toUtc().millisecondsSinceEpoch}-${++_counter}';
    final cropRel = 'crops/$sampleId.png';
    final record = <String, Object?>{
      'schema_version': '1.0',
      'sample_id': sampleId,
      'recorded_at': _clock().toUtc().toIso8601String(),
      'source': source.wire,
      'line_role': lineRole,
      'ground_truth': trimmed,
      'ocr_pass0': ocrPass0,
      'ocr_pass1': ocrPass1,
      'supersedes_sample_id': prev?.sampleId,
      'crop_file': cropRel,
      'bounds': {'width': _round2(b.width), 'height': _round2(b.height)},
      'strokes': serializedStrokes,
    };

    try {
      await _cropsDir.create(recursive: true);
      final singlePlan = CropPlan({'L1': objectId}, b, 2.0);
      final png = await CropRenderer(notebook, paddingPx: 12).renderPng(singlePlan, marginLabels: false);
      await File('${directory.path}/$cropRel').writeAsBytes(png, flush: true);
      await _samplesFile.writeAsString('${jsonEncode(record)}\n', mode: FileMode.append, flush: true);
      _recordedByObject[objectId] = (sampleId: sampleId, groundTruth: trimmed);
      _sampleCount++;
      notifyListeners();
      return sampleId;
    } on Object {
      return null;
    }
  }

  /// Deletes all recorded samples and crops while preserving `prefs.json`.
  Future<void> clearAll() async {
    try {
      if (await _samplesFile.exists()) await _samplesFile.delete();
      if (await _cropsDir.exists()) await _cropsDir.delete(recursive: true);
    } on Object {
      // Best-effort cleanup.
    }
    _recordedByObject.clear();
    _sampleCount = 0;
    notifyListeners();
  }

  static double _round2(double v) => (v * 100).roundToDouble() / 100;
  static double _round3(double v) => (v * 1000).roundToDouble() / 1000;
}
