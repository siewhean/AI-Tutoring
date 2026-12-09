import AVFoundation
import Flutter
import Foundation

/// On-device iOS speech (`V01`) using `AVSpeechSynthesizer` so the tutor speaks
/// pack captions aloud in sync with `LessonPlayer` and halts immediately on Stop.
final class SpeechPlugin: NSObject, FlutterPlugin {
  private let synthesizer = AVSpeechSynthesizer()

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "com.siewhean.ainotebook/speech",
      binaryMessenger: registrar.messenger()
    )
    let instance = SpeechPlugin()
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "speak":
      guard let args = call.arguments as? [String: Any],
            let text = args["text"] as? String else {
        result(FlutterError(code: "bad_args", message: "missing text", details: nil))
        return
      }
      let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
      synthesizer.stopSpeaking(at: .immediate)
      if !trimmed.isEmpty {
        let utterance = AVSpeechUtterance(string: trimmed)
        utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        synthesizer.speak(utterance)
      }
      result(nil)

    case "stop":
      synthesizer.stopSpeaking(at: .immediate)
      result(nil)

    default:
      result(FlutterMethodNotImplemented)
    }
  }
}
