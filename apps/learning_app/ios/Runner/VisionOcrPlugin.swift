import Flutter
import UIKit
import Vision

/// On-device handwriting OCR for single algebra line crops using Apple's built-in
/// Vision framework (`VNRecognizeTextRequest`), so recognition runs on the iPad
/// Neural Engine with zero cloud calls and zero extra disk space on the laptop.
final class VisionOcrPlugin: NSObject, FlutterPlugin {
  private let coreML = CoreMLMathOcr()

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "com.siewhean.ainotebook/vision_ocr",
      binaryMessenger: registrar.messenger()
    )
    let instance = VisionOcrPlugin()
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    if call.method == "modelStatus" {
      coreML.reloadIfNeeded()
      result([
        "coreml_loaded": coreML.isLoaded,
        "engine_pass0": coreML.isLoaded ? "coreml" : "apple_vision",
        "engine_pass1": "apple_vision",
      ])
      return
    }
    guard call.method == "recognizeLine" else {
      result(FlutterMethodNotImplemented)
      return
    }
    guard
      let args = call.arguments as? [String: Any],
      let typedData = args["png"] as? FlutterStandardTypedData
    else {
      result(FlutterError(code: "bad_args", message: "missing png bytes", details: nil))
      return
    }
    let variant = (args["variant"] as? Int) ?? 0
    let strokes = args["strokes"] as? [[[Double]]]
    let lineHeight = (args["lineHeight"] as? Double) ?? 0.0
    let pngData = typedData.data

    DispatchQueue.global(qos: .userInitiated).async {
      if variant == 0, let strokes = strokes, !strokes.isEmpty, lineHeight > 0 {
        self.coreML.reloadIfNeeded()
        if self.coreML.isLoaded, let mlText = self.coreML.recognize(strokes: strokes, height: lineHeight) {
          DispatchQueue.main.async { result(mlText) }
          return
        }
      }

      guard let cgImage = UIImage(data: pngData)?.cgImage else {
        DispatchQueue.main.async { result("") }
        return
      }

      let request = VNRecognizeTextRequest()
      request.recognitionLevel = .accurate
      request.usesLanguageCorrection = false
      request.recognitionLanguages = ["en-US"]
      if variant != 0 {
        request.customWords = [
          "x", "y", "z", "a", "b", "c", "m", "n", "k", "p", "r", "t", "w",
          "+", "-", "=", "(", ")",
        ]
      }

      let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
      do {
        try handler.perform([request])
      } catch {
        DispatchQueue.main.async {
          result(FlutterError(code: "vision_error", message: error.localizedDescription, details: nil))
        }
        return
      }

      let observations = (request.results ?? []).sorted {
        $0.boundingBox.minX < $1.boundingBox.minX
      }
      let joined = observations
        .compactMap { $0.topCandidates(1).first?.string }
        .joined(separator: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines)

      DispatchQueue.main.async {
        result(joined)
      }
    }
  }
}
