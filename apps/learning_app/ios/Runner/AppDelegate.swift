import Flutter
import UIKit
import UIKit.UIGestureRecognizerSubclass

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "PencilInputPlugin") {
      PencilInputPlugin.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "VisionOcrPlugin") {
      VisionOcrPlugin.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "KeychainPlugin") {
      KeychainPlugin.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "SpeechPlugin") {
      SpeechPlugin.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "PdfImportPlugin") {
      PdfImportPlugin.register(with: registrar)
    }
  }
}

// MARK: - Apple Pencil input at full rate
//
// Flutter delivers one Pencil sample per frame (about 60 a second on iPad Air 5). UIKit keeps
// the Pencil's full 240 Hz samples as coalesced touches and offers predicted touches a few
// milliseconds ahead. This plugin watches Pencil touches on the Flutter view without taking
// them (Flutter still gets every event) and streams those extra samples to Dart, plus Pencil
// double taps. Dart decides what to use; nothing here changes what Flutter receives.
//
// Wire format, one event per UIKit touch phase, on EventChannel "ai_tutoring/pencil":
//   {"type": "samples", "phase": "began"|"moved"|"ended"|"cancelled",
//    "coalesced": Float64List, "predicted": Float64List}
//   each sample is 6 doubles: x, y (logical points in the Flutter view), time in microseconds
//   (the same clock as Flutter's PointerEvent.timeStamp), force 0...1, altitude (radians),
//   azimuth (radians).
//   {"type": "doubleTap", "preferred": "switchEraser"|"switchPrevious"|"showColorPalette"|"ignore"}

final class PencilInputPlugin: NSObject, FlutterPlugin, FlutterStreamHandler, UIPencilInteractionDelegate {
  private var sink: FlutterEventSink?
  private weak var registrar: FlutterPluginRegistrar?
  private var recognizer: PencilSampleRecognizer?
  private var pencilInteraction: UIPencilInteraction?

  static func register(with registrar: FlutterPluginRegistrar) {
    let instance = PencilInputPlugin()
    instance.registrar = registrar
    let channel = FlutterEventChannel(name: "ai_tutoring/pencil", binaryMessenger: registrar.messenger())
    channel.setStreamHandler(instance)
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    sink = events
    attachIfNeeded()
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    sink = nil
    return nil
  }

  /// The Flutter view exists by the time Dart listens; attach the observers to it once.
  private func attachIfNeeded() {
    guard recognizer == nil, let view = registrar?.viewController?.view else { return }
    let r = PencilSampleRecognizer()
    r.onSamples = { [weak self] phase, coalesced, predicted in
      self?.sink?([
        "type": "samples",
        "phase": phase,
        "coalesced": FlutterStandardTypedData(float64: coalesced.withUnsafeBufferPointer { Data(buffer: $0) }),
        "predicted": FlutterStandardTypedData(float64: predicted.withUnsafeBufferPointer { Data(buffer: $0) }),
      ])
    }
    view.addGestureRecognizer(r)
    recognizer = r

    let interaction = UIPencilInteraction()
    interaction.delegate = self
    view.addInteraction(interaction)
    pencilInteraction = interaction
  }

  // Pencil (2nd generation) double tap. The user's own iPad setting says what it should do.
  func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
    let preferred: String
    switch UIPencilInteraction.preferredTapAction {
    case .switchEraser: preferred = "switchEraser"
    case .switchPrevious: preferred = "switchPrevious"
    case .showColorPalette: preferred = "showColorPalette"
    case .ignore: preferred = "ignore"
    default: preferred = "switchEraser"
    }
    sink?(["type": "doubleTap", "preferred": preferred])
  }
}

/// Observes Pencil touches only. It never recognises, never cancels or delays touches, and
/// lets every other recogniser run, so Flutter's own input is untouched.
final class PencilSampleRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
  var onSamples: ((String, [Double], [Double]) -> Void)?

  override init(target: Any?, action: Selector?) {
    super.init(target: target, action: action)
    cancelsTouchesInView = false
    delaysTouchesBegan = false
    delaysTouchesEnded = false
    allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
    delegate = self
  }

  convenience init() {
    self.init(target: nil, action: nil)
  }

  func gestureRecognizer(
    _ gestureRecognizer: UIGestureRecognizer,
    shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
  ) -> Bool {
    return true
  }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    report("began", touches, event)
  }

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
    report("moved", touches, event)
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
    report("ended", touches, event)
    state = .failed // done watching this touch; never blocks anything
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
    report("cancelled", touches, event)
    state = .failed
  }

  override func reset() {
    super.reset()
  }

  private func report(_ phase: String, _ touches: Set<UITouch>, _ event: UIEvent) {
    guard let view = view, let touch = touches.first(where: { $0.type == .pencil }) else { return }
    var coalesced: [Double] = []
    for t in event.coalescedTouches(for: touch) ?? [touch] {
      append(&coalesced, t, in: view)
    }
    var predicted: [Double] = []
    if phase == "began" || phase == "moved" {
      for t in event.predictedTouches(for: touch) ?? [] {
        append(&predicted, t, in: view)
      }
    }
    onSamples?(phase, coalesced, predicted)
  }

  private func append(_ out: inout [Double], _ t: UITouch, in view: UIView) {
    let p = t.preciseLocation(in: view)
    let maxForce = t.maximumPossibleForce > 0 ? t.maximumPossibleForce : 1
    out.append(Double(p.x))
    out.append(Double(p.y))
    out.append(t.timestamp * 1_000_000)
    out.append(Double(min(1, max(0, t.force / maxForce))))
    out.append(Double(t.altitudeAngle))
    out.append(Double(t.azimuthAngle(in: view)))
  }
}
