
import 'package:flutter/services.dart';

/// A line of printed text found in a picture: what it says and where, as fractions of the
/// picture's width and height (0..1, top-left origin).
typedef PrintedLine = ({String text, Rect box});

/// Reads printed text (a worksheet photo, an imported PDF) on the device. Null when reading is
/// not available here, so the tutor goes on with the ink and typed lines alone.
abstract interface class PrintedTextReader {
  Future<List<PrintedLine>?> read(Uint8List png);
}

/// Apple Vision's text recogniser, through `VisionOcrPlugin.swift` (`recognizeText`). Nothing
/// leaves the iPad.
class AppleVisionTextReader implements PrintedTextReader {
  AppleVisionTextReader({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel('com.siewhean.ainotebook/vision_ocr');

  final MethodChannel _channel;

  @override
  Future<List<PrintedLine>?> read(Uint8List png) async {
    try {
      final res = await _channel.invokeListMethod<Object?>('recognizeText', {'png': png});
      if (res == null) return null;
      return [
        for (final r in res.whereType<Map<Object?, Object?>>())
          if (r['text'] is String && (r['text']! as String).trim().isNotEmpty)
            (
              text: (r['text']! as String).trim(),
              box: Rect.fromLTWH(_d(r['x']), _d(r['y']), _d(r['w']), _d(r['h'])),
            ),
      ];
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  static double _d(Object? v) => v is num ? v.toDouble() : 0;
}
