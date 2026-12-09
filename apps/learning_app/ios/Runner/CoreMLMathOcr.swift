import CoreML
import Foundation

/// On-device CoreML online-stroke math recognizer (`MathLineOCR.mlmodelc` + `vocab.json`).
///
/// Mirrors `ml/features.py` bit-for-bit: height-normalized arc-length resampling,
/// 4D `[dx, dy, pen_down, pen_up]` features padded to `max_steps` (256), and
/// greedy CTC decoding. Falls back gracefully (`isLoaded == false`) when no
/// compiled model is present in `Documents/models/` or `Bundle.main`.
final class CoreMLMathOcr {
  private struct VocabConfig: Decodable {
    let chars: [String]
    let max_steps: Int
    let step_norm: Double
    let downsample: Int
  }

  private let lock = NSLock()
  private var model: MLModel?
  private var config: VocabConfig?

  var isLoaded: Bool {
    lock.lock()
    defer { lock.unlock() }
    return model != nil && config != nil
  }

  func reloadIfNeeded() {
    lock.lock()
    let already = (model != nil && config != nil)
    lock.unlock()
    if already { return }

    let fm = FileManager.default
    var candidates: [(URL, URL)] = []
    if let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
      let modelsDir = docs.appendingPathComponent("models", isDirectory: true)
      candidates.append((
        modelsDir.appendingPathComponent("MathLineOCR.mlmodelc", isDirectory: true),
        modelsDir.appendingPathComponent("vocab.json", isDirectory: false)
      ))
    }
    if let bundledModel = Bundle.main.url(forResource: "MathLineOCR", withExtension: "mlmodelc"),
       let bundledVocab = Bundle.main.url(forResource: "vocab", withExtension: "json") {
      candidates.append((bundledModel, bundledVocab))
    }

    for (modelUrl, vocabUrl) in candidates {
      guard fm.fileExists(atPath: modelUrl.path),
            fm.fileExists(atPath: vocabUrl.path),
            let vocabData = try? Data(contentsOf: vocabUrl),
            let decoded = try? JSONDecoder().decode(VocabConfig.self, from: vocabData) else {
        continue
      }
      let mlConfig = MLModelConfiguration()
      mlConfig.computeUnits = .all
      if let loaded = try? MLModel(contentsOf: modelUrl, configuration: mlConfig) {
        lock.lock()
        self.model = loaded
        self.config = decoded
        lock.unlock()
        return
      }
    }
  }

  func recognize(strokes: [[[Double]]], height: Double) -> String? {
    lock.lock()
    let m = self.model
    let cfg = self.config
    lock.unlock()
    guard let model = m, let config = cfg else { return nil }

    let (features, validSteps) = Self.extractStrokeFeatures(
      strokes: strokes,
      height: height,
      maxSteps: config.max_steps,
      stepNorm: config.step_norm
    )
    if validSteps == 0 { return nil }

    guard let inputArray = try? MLMultiArray(
      shape: [1, NSNumber(value: config.max_steps), 4],
      dataType: .float32
    ) else {
      return nil
    }
    let ptr = inputArray.dataPointer.bindMemory(to: Float32.self, capacity: features.count)
    for i in 0..<features.count {
      ptr[i] = features[i]
    }

    guard let provider = try? MLDictionaryFeatureProvider(dictionary: [
      "strokes": MLFeatureValue(multiArray: inputArray)
    ]),
      let output = try? model.prediction(from: provider),
      let logits = output.featureValue(for: "logits")?.multiArrayValue else {
      return nil
    }

    let ds = max(1, config.downsample)
    let validFrames = max(1, (validSteps + ds - 1) / ds)
    let decoded = Self.ctcGreedyDecode(
      logits: logits,
      validFrames: validFrames,
      vocabChars: config.chars
    )
    return decoded.isEmpty ? nil : decoded
  }

  static func extractStrokeFeatures(
    strokes: [[[Double]]],
    height: Double,
    maxSteps: Int,
    stepNorm: Double
  ) -> ([Float], Int) {
    let invH = 1.0 / max(height, 1.0)
    var feats = [Float]()
    feats.reserveCapacity(maxSteps * 4)
    var hasPrev = false
    var prevX = 0.0
    var prevY = 0.0
    var validSteps = 0

    for stroke in strokes {
      var scaled = [(Double, Double)]()
      scaled.reserveCapacity(stroke.count)
      for pt in stroke where pt.count >= 2 {
        scaled.append((pt[0] * invH, pt[1] * invH))
      }
      if scaled.isEmpty { continue }

      let resampled = resamplePolyline(scaled, step: stepNorm)
      let lastIdx = resampled.count - 1
      for (idx, (x, y)) in resampled.enumerated() {
        let dx = hasPrev ? (x - prevX) : 0.0
        let dy = hasPrev ? (y - prevY) : 0.0
        let isLast = (idx == lastIdx)
        feats.append(Float(dx))
        feats.append(Float(dy))
        feats.append(isLast ? 0.0 : 1.0)
        feats.append(isLast ? 1.0 : 0.0)
        prevX = x
        prevY = y
        hasPrev = true
        validSteps += 1
        if validSteps >= maxSteps {
          return (feats, maxSteps)
        }
      }
    }

    while validSteps < maxSteps {
      feats.append(contentsOf: [0.0, 0.0, 0.0, 0.0])
      validSteps += 1
      if feats.count >= maxSteps * 4 { break }
    }
    let actualValid = feats.count / 4 - (maxSteps * 4 - feats.count) / 4
    _ = actualValid
    // Recompute exact valid count before padding.
    var nonZeroSteps = 0
    for s in 0..<maxSteps {
      let base = s * 4
      if feats[base] != 0 || feats[base + 1] != 0 || feats[base + 2] != 0 || feats[base + 3] != 0 {
        nonZeroSteps = s + 1
      }
    }
    return (feats, nonZeroSteps)
  }

  private static func resamplePolyline(_ pts: [(Double, Double)], step: Double) -> [(Double, Double)] {
    if pts.count <= 1 { return pts }
    var cum = [0.0]
    cum.reserveCapacity(pts.count)
    for i in 1..<pts.count {
      let dx = pts[i].0 - pts[i - 1].0
      let dy = pts[i].1 - pts[i - 1].1
      cum.append(cum[i - 1] + hypot(dx, dy))
    }
    let total = cum[cum.count - 1]
    if total <= 1e-6 { return [pts[0]] }

    let nSeg = max(1, Int(ceil(total / step)))
    var out = [pts[0]]
    out.reserveCapacity(nSeg + 1)
    var segIdx = 0
    if nSeg > 1 {
      for k in 1..<nSeg {
        let target = total * Double(k) / Double(nSeg)
        while segIdx + 1 < cum.count && cum[segIdx + 1] < target {
          segIdx += 1
        }
        let s0 = cum[segIdx]
        let s1 = cum[segIdx + 1]
        let alpha = (s1 <= s0) ? 0.0 : (target - s0) / (s1 - s0)
        let x = pts[segIdx].0 + alpha * (pts[segIdx + 1].0 - pts[segIdx].0)
        let y = pts[segIdx].1 + alpha * (pts[segIdx + 1].1 - pts[segIdx].1)
        out.append((x, y))
      }
    }
    out.append(pts[pts.count - 1])
    return out
  }

  static func ctcGreedyDecode(
    logits: MLMultiArray,
    validFrames: Int,
    vocabChars: [String]
  ) -> String {
    guard logits.shape.count == 3 else { return "" }
    let frames = min(logits.shape[1].intValue, validFrames)
    let classes = logits.shape[2].intValue
    let stride1 = logits.strides[1].intValue
    let stride2 = logits.strides[2].intValue
    let ptr = logits.dataPointer.bindMemory(to: Float32.self, capacity: logits.count)

    var result = ""
    var prev = -1
    for t in 0..<frames {
      var bestIdx = 0
      var bestVal = -Float32.greatestFiniteMagnitude
      let rowOffset = t * stride1
      for c in 0..<classes {
        let val = ptr[rowOffset + c * stride2]
        if val > bestVal {
          bestVal = val
          bestIdx = c
        }
      }
      if bestIdx != 0 && bestIdx != prev && bestIdx <= vocabChars.count {
        result += vocabChars[bestIdx - 1]
      }
      prev = bestIdx
    }
    return result.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
