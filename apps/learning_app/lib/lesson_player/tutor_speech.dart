import 'dart:async';

import 'package:flutter/services.dart';

/// Speaks pack captions aloud (`V01`) and stops immediately on `Stop` or edit.
abstract interface class TutorSpeaker {
  void speak(String text);
  void stop();
}

/// Calls iOS `AVSpeechSynthesizer` via [MethodChannel] (`SpeechPlugin.swift`).
class IosTutorSpeaker implements TutorSpeaker {
  IosTutorSpeaker({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel('com.siewhean.ainotebook/speech');

  final MethodChannel _channel;

  @override
  void speak(String text) {
    unawaited(_invoke('speak', {'text': text}));
  }

  @override
  void stop() {
    unawaited(_invoke('stop'));
  }

  Future<void> _invoke(String method, [Map<String, Object?>? args]) async {
    try {
      await _channel.invokeMethod<void>(method, args);
    } on MissingPluginException {
      // Ignore when native plugin is absent (tests / non-iOS).
    } on PlatformException {
      // Ignore platform speech errors so tutoring continues with captions.
    }
  }
}
