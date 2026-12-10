import Flutter
import PDFKit
import UIKit
import UniformTypeIdentifiers

/// Native iOS PDF worksheet picker, validator, and cropped flat-PNG renderer (N03 / S01).
///
/// Channel: `com.siewhean.ainotebook/pdf`
/// Methods:
/// - `pickPdf`: presents UIDocumentPickerViewController (.pdf), validates size/header/tokens/encryption/pageCount,
///   copies into temp dir, and returns `{path, title, pageCount}` or `nil` on cancel.
/// - `renderPage`: `{path, pageIndex, maxPixels, crop?}` -> PNG bytes rendered on white background.
/// - `cleanup`: `{path}` -> deletes temporary PDF copy inside `NSTemporaryDirectory()`.
final class PdfImportPlugin: NSObject, FlutterPlugin, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
  private static let maxFileBytes = 20 * 1024 * 1024
  private static let maxPages = 50
  private static let maxRenderPixels = 1536
  private static let maxAspectRatio: CGFloat = 5.0
  private static let forbiddenTokens: [String] = ["/JavaScript", "/JS", "/Launch", "/RichMedia", "/EmbeddedFile"]

  private weak var registrar: FlutterPluginRegistrar?
  private var pendingPickResult: FlutterResult?

  static func register(with registrar: FlutterPluginRegistrar) {
    let instance = PdfImportPlugin()
    instance.registrar = registrar
    let channel = FlutterMethodChannel(name: "com.siewhean.ainotebook/pdf", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "pickPdf":
      pickPdf(result: result)
    case "renderPage":
      guard let args = call.arguments as? [String: Any],
            let path = args["path"] as? String,
            let pageIndex = args["pageIndex"] as? Int else {
        result(FlutterError(code: "bad_args", message: "Missing path or pageIndex", details: nil))
        return
      }
      let maxPixels = min(max((args["maxPixels"] as? Int) ?? Self.maxRenderPixels, 64), Self.maxRenderPixels)
      let crop = args["crop"] as? [Double]
      renderPage(path: path, pageIndex: pageIndex, maxPixels: maxPixels, crop: crop, result: result)
    case "cleanup":
      if let args = call.arguments as? [String: Any], let path = args["path"] as? String {
        cleanup(path: path)
      }
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func activeViewController() -> UIViewController? {
    if let vc = registrar?.viewController { return vc }
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    for scene in scenes where scene.activationState == .foregroundActive {
      if let root = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController {
        return root
      }
    }
    return scenes.first?.windows.first?.rootViewController
  }

  private func pickPdf(result: @escaping FlutterResult) {
    DispatchQueue.main.async {
      guard self.pendingPickResult == nil else {
        result(FlutterError(code: "busy", message: "A PDF picker is already open.", details: nil))
        return
      }
      guard let host = self.activeViewController() else {
        result(FlutterError(code: "unavailable", message: "No active view controller.", details: nil))
        return
      }
      self.pendingPickResult = result
      let picker = UIDocumentPickerViewController(forOpeningContentTypes: [UTType.pdf], asCopy: true)
      picker.delegate = self
      picker.allowsMultipleSelection = false
      picker.presentationController?.delegate = self
      host.present(picker, animated: true)
    }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    let cb = pendingPickResult
    pendingPickResult = nil
    cb?(nil)
  }

  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    let cb = pendingPickResult
    pendingPickResult = nil
    cb?(nil)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    let cb = pendingPickResult
    pendingPickResult = nil
    guard let url = urls.first else {
      cb?(nil)
      return
    }
    DispatchQueue.global(qos: .userInitiated).async {
      do {
        let payload = try self.validateAndStage(url: url)
        DispatchQueue.main.async { cb?(payload) }
      } catch let err as NSError {
        DispatchQueue.main.async {
          cb?(FlutterError(code: err.domain, message: err.localizedDescription, details: nil))
        }
      }
    }
  }

  private func validateAndStage(url: URL) throws -> [String: Any] {
    let accessed = url.startAccessingSecurityScopedResource()
    defer {
      if accessed { url.stopAccessingSecurityScopedResource() }
    }
    let data = try Data(contentsOf: url, options: .mappedIfSafe)
    if data.isEmpty {
      throw NSError(domain: "pdf_empty", code: 1, userInfo: [NSLocalizedDescriptionKey: "That PDF file is empty."])
    }
    if data.count > Self.maxFileBytes {
      throw NSError(domain: "pdf_too_large", code: 2, userInfo: [NSLocalizedDescriptionKey: "That PDF is larger than 20 MB."])
    }
    if !data.starts(with: Data("%PDF-".utf8)) {
      throw NSError(domain: "pdf_invalid", code: 3, userInfo: [NSLocalizedDescriptionKey: "That file does not look like a valid PDF."])
    }
    if let text = String(data: data, encoding: .isoLatin1), Self.containsForbiddenToken(in: text) {
      throw NSError(
        domain: "pdf_unsafe_content",
        code: 4,
        userInfo: [NSLocalizedDescriptionKey: "This PDF contains scripts, launch actions, or embedded files and cannot be opened."]
      )
    }

    let tmpUrl = FileManager.default.temporaryDirectory
      .appendingPathComponent("pdf-import-\(UUID().uuidString).pdf")
    try data.write(to: tmpUrl, options: .atomic)

    guard let doc = PDFDocument(url: tmpUrl) else {
      try? FileManager.default.removeItem(at: tmpUrl)
      throw NSError(domain: "pdf_invalid", code: 5, userInfo: [NSLocalizedDescriptionKey: "Could not open that PDF document."])
    }
    if doc.isEncrypted || doc.isLocked {
      try? FileManager.default.removeItem(at: tmpUrl)
      throw NSError(domain: "pdf_encrypted", code: 6, userInfo: [NSLocalizedDescriptionKey: "Encrypted or password-protected PDFs are not supported."])
    }
    if doc.pageCount < 1 || doc.pageCount > Self.maxPages {
      try? FileManager.default.removeItem(at: tmpUrl)
      throw NSError(domain: "pdf_too_many_pages", code: 7, userInfo: [NSLocalizedDescriptionKey: "PDFs must have between 1 and \(Self.maxPages) pages."])
    }
    return [
      "path": tmpUrl.path,
      "title": url.lastPathComponent,
      "pageCount": doc.pageCount,
    ]
  }

  private static func containsForbiddenToken(in text: String) -> Bool {
    let scalars = Array(text.unicodeScalars)
    let delimiters: Set<UInt32> = [0x2F, 0x28, 0x29, 0x3C, 0x3E, 0x5B, 0x5D, 0x7B, 0x7D]
    for token in forbiddenTokens {
      var searchStart = text.startIndex
      while let range = text.range(of: token, range: searchStart..<text.endIndex) {
        if range.upperBound == text.endIndex { return true }
        let nextScalar = text[range.upperBound].unicodeScalars.first?.value ?? 0
        if nextScalar <= 0x20 || delimiters.contains(nextScalar) {
          return true
        }
        searchStart = range.upperBound
      }
    }
    _ = scalars
    return false
  }

  private func renderPage(path: String, pageIndex: Int, maxPixels: Int, crop: [Double]?, result: @escaping FlutterResult) {
    DispatchQueue.global(qos: .userInitiated).async {
      let url = URL(fileURLWithPath: path)
      guard let doc = PDFDocument(url: url),
            pageIndex >= 0,
            pageIndex < doc.pageCount,
            let page = doc.page(at: pageIndex) else {
        DispatchQueue.main.async {
          result(FlutterError(code: "pdf_invalid_page", message: "Invalid PDF page.", details: nil))
        }
        return
      }

      let bounds = page.bounds(for: .cropBox)
      let pw = bounds.width
      let ph = bounds.height
      guard pw > 1, ph > 1, max(pw / ph, ph / pw) <= Self.maxAspectRatio else {
        DispatchQueue.main.async {
          result(FlutterError(code: "pdf_invalid_page", message: "PDF page dimensions are invalid.", details: nil))
        }
        return
      }

      var nx: CGFloat = 0
      var ny: CGFloat = 0
      var nw: CGFloat = 1
      var nh: CGFloat = 1
      if let crop = crop, crop.count == 4 {
        nx = CGFloat(min(max(crop[0], 0.0), 0.95))
        ny = CGFloat(min(max(crop[1], 0.0), 0.95))
        nw = CGFloat(min(max(crop[2], 0.05), 1.0 - Double(nx)))
        nh = CGFloat(min(max(crop[3], 0.05), 1.0 - Double(ny)))
      }

      let srcW = pw * nw
      let srcH = ph * nh
      let scale = CGFloat(maxPixels) / max(srcW, srcH)
      let outW = max(1, Int((srcW * scale).rounded()))
      let outH = max(1, Int((srcH * scale).rounded()))

      let format = UIGraphicsImageRendererFormat()
      format.scale = 1.0
      format.opaque = true
      let renderer = UIGraphicsImageRenderer(size: CGSize(width: outW, height: outH), format: format)
      let img = renderer.image { ctx in
        let cg = ctx.cgContext
        cg.setFillColor(UIColor.white.cgColor)
        cg.fill(CGRect(x: 0, y: 0, width: outW, height: outH))

        // Flip UIKit top-left coordinates to PDF bottom-left coordinates and translate to cropped sub-rect.
        cg.translateBy(x: 0, y: CGFloat(outH))
        cg.scaleBy(x: scale, y: -scale)
        cg.translateBy(x: -(bounds.minX + nx * pw), y: -(bounds.minY + (1.0 - ny - nh) * ph))
        page.draw(with: .cropBox, to: cg)
      }

      guard let png = img.pngData() else {
        DispatchQueue.main.async {
          result(FlutterError(code: "pdf_render", message: "Could not encode worksheet PNG.", details: nil))
        }
        return
      }
      DispatchQueue.main.async {
        result(FlutterStandardTypedData(bytes: png))
      }
    }
  }

  private func cleanup(path: String) {
    let tmpDir = FileManager.default.temporaryDirectory.standardizedFileURL.path
    let target = URL(fileURLWithPath: path).standardizedFileURL
    if target.path.hasPrefix(tmpDir) {
      try? FileManager.default.removeItem(at: target)
    }
  }
}
