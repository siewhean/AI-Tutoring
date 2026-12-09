import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// One full-rate Apple Pencil sample from UIKit, in global logical pixels.
class PencilSample {
  const PencilSample(this.x, this.y, this.timeUs, this.force, this.altitude, this.azimuth);

  final double x;
  final double y;

  /// Microseconds on the same clock as Flutter's PointerEvent.timeStamp.
  final double timeUs;
  final double force; // 0 to 1
  final double altitude; // radians, pi/2 is upright
  final double azimuth; // radians

  /// Flutter's tilt: 0 is upright.
  double get tilt => (1.5707963 - altitude).clamp(0.0, 1.5707963).toDouble();
}

/// What a Pencil double tap should do, from the user's own iPad setting.
enum PencilTapAction { switchEraser, switchPrevious, showColorPalette, ignore }

sealed class PencilEvent {
  const PencilEvent();
}

class PencilSamples extends PencilEvent {
  const PencilSamples(this.phase, this.coalesced, this.predicted);
  final String phase; // began, moved, ended, cancelled
  final List<PencilSample> coalesced;
  final List<PencilSample> predicted;
}

class PencilDoubleTap extends PencilEvent {
  const PencilDoubleTap(this.action);
  final PencilTapAction action;
}

/// Full-rate Pencil samples (240 Hz coalesced plus predicted) and double taps from the iOS
/// runner (AppDelegate.swift). On other platforms, in tests, or with
/// --dart-define=PENCIL_HIRES=false the stream is empty and the notebook uses Flutter's
/// own pointer events, as before.
class PencilInput {
  PencilInput._();
  static final PencilInput instance = PencilInput._();

  static const bool hiResEnabled = bool.fromEnvironment('PENCIL_HIRES', defaultValue: true);
  static const _channel = EventChannel('ai_tutoring/pencil');

  Stream<PencilEvent>? _events;

  /// Lets widget tests play native Pencil events.
  @visibleForTesting
  static Stream<PencilEvent>? debugEventsOverride;

  Stream<PencilEvent> get events {
    if (debugEventsOverride != null) return debugEventsOverride!;
    if (defaultTargetPlatform != TargetPlatform.iOS || kIsWeb) return const Stream.empty();
    return _events ??= _channel
        .receiveBroadcastStream()
        .map(decode)
        .where((e) => e != null)
        .cast<PencilEvent>()
        .handleError((Object _) {}, test: (e) => e is MissingPluginException)
        .asBroadcastStream();
  }

  /// Parses one channel message. Public for tests.
  static PencilEvent? decode(dynamic raw) {
    if (raw is! Map) return null;
    switch (raw['type']) {
      case 'samples':
        return PencilSamples(
          raw['phase'] as String? ?? 'moved',
          _samples(raw['coalesced']),
          _samples(raw['predicted']),
        );
      case 'doubleTap':
        return PencilDoubleTap(switch (raw['preferred']) {
          'switchPrevious' => PencilTapAction.switchPrevious,
          'showColorPalette' => PencilTapAction.showColorPalette,
          'ignore' => PencilTapAction.ignore,
          _ => PencilTapAction.switchEraser,
        });
    }
    return null;
  }

  static List<PencilSample> _samples(dynamic v) {
    final Float64List? f = v is Float64List
        ? v
        : v is List
            ? Float64List.fromList(v.cast<num>().map((n) => n.toDouble()).toList())
            : null;
    if (f == null) return const [];
    return [
      for (var i = 0; i + 5 < f.length; i += 6) PencilSample(f[i], f[i + 1], f[i + 2], f[i + 3], f[i + 4], f[i + 5]),
    ];
  }
}
