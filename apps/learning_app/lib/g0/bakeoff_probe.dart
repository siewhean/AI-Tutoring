import 'dart:convert';
import 'dart:io';
import 'dart:ui' show FrameTiming;

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:path_provider/path_provider.dart';

/// G0 instrumentation for the Flutter side of the ink bake off.
///
/// Turn it on with:  flutter run --release --dart-define=G0_PROBE=true
/// It records, per stroke, the pointer kind, event count, intervals between move
/// events and whether pressure and tilt arrive; and, per frame, build and raster
/// times. Save writes a JSON file to the app's Documents folder (visible in the
/// Files app when UIFileSharingEnabled is set) for docs/g0-bakeoff.md.
///
/// What it cannot see: touch to photon latency (film the screen at high frame
/// rate) and whether iOS predicted touches reach Flutter (compare the move
/// event rate here with the PencilKit spike on the same strokes).
class BakeoffProbe {
  BakeoffProbe._();
  static final BakeoffProbe instance = BakeoffProbe._();

  static const enabled = bool.fromEnvironment('G0_PROBE');

  final List<Map<String, Object?>> _strokes = [];
  final List<int> _buildUs = [];
  final List<int> _rasterUs = [];
  final List<int> _totalUs = [];
  Duration? _last;
  List<double> _intervals = [];
  int _events = 0;
  bool _pressure = false, _tilt = false;
  PointerDeviceKind? _kind;
  bool _listening = false;

  void start() {
    if (!enabled || _listening) return;
    _listening = true;
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
  }

  void _onTimings(List<FrameTiming> timings) {
    for (final t in timings) {
      _buildUs.add(t.buildDuration.inMicroseconds);
      _rasterUs.add(t.rasterDuration.inMicroseconds);
      _totalUs.add(t.totalSpan.inMicroseconds);
    }
  }

  void down(PointerDownEvent e) {
    if (!enabled) return;
    _kind = e.kind;
    _last = e.timeStamp;
    _intervals = [];
    _events = 1;
    _pressure = e.pressureMax > e.pressureMin;
    _tilt = e.tilt != 0;
  }

  void move(PointerMoveEvent e) {
    if (!enabled || _last == null) return;
    _intervals.add((e.timeStamp - _last!).inMicroseconds / 1000.0);
    _last = e.timeStamp;
    _events++;
    if (e.tilt != 0) _tilt = true;
  }

  void up() {
    if (!enabled || _last == null) return;
    final sorted = List.of(_intervals)..sort();
    _strokes.add({
      'kind': _kind?.name,
      'events': _events,
      'median_interval_ms': sorted.isEmpty ? null : sorted[sorted.length ~/ 2],
      'p95_interval_ms': sorted.isEmpty ? null : sorted[((sorted.length - 1) * 0.95).round()],
      'pressure_reported': _pressure,
      'tilt_reported': _tilt,
    });
    _last = null;
  }

  static Map<String, Object?> _summary(List<int> us) {
    if (us.isEmpty) return {'frames': 0};
    final s = List.of(us)..sort();
    double ms(int v) => v / 1000.0;
    return {
      'frames': s.length,
      'median_ms': ms(s[s.length ~/ 2]),
      'p95_ms': ms(s[((s.length - 1) * 0.95).round()]),
      'over_16_7_ms': s.where((v) => v > 16700).length,
    };
  }

  String liveSummary() {
    final total = _summary(_totalUs);
    return 'strokes ${_strokes.length} · frames ${total['frames']} · '
        'p95 frame ${total['p95_ms'] ?? '-'} ms · slow frames ${total['over_16_7_ms'] ?? 0}';
  }

  Future<File> save({required String device, required String note}) async {
    final dir = await getApplicationDocumentsDirectory();
    final f = File('${dir.path}/g0_flutter_${DateTime.now().toUtc().toIso8601String().replaceAll(':', '-')}.json');
    final body = {
      'renderer': 'flutter_custom_painter',
      'device': device,
      'note': note,
      'build': _summary(_buildUs),
      'raster': _summary(_rasterUs),
      'total': _summary(_totalUs),
      'strokes': _strokes,
    };
    await f.writeAsString(const JsonEncoder.withIndent('  ').convert(body));
    return f;
  }
}
