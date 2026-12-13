import CoreGraphics
import Foundation

/// Continuous changes in the dog's own drawing coordinates, measured from top to bottom.
struct PetPosture: Equatable {
  let thinness: Double
  let narrowing: Double
  let slouch: Double
  let earDrop: Double
  static let healthy = PetPosture(thinness: 0, maxTorsoNarrowing: 0, maxSlouch: 0, maxEarDrop: 0)

  init(thinness: Double, maxTorsoNarrowing: Double, maxSlouch: Double, maxEarDrop: Double) {
    let amount = min(1, max(0, thinness))
    self.thinness = amount
    narrowing = amount * min(0.6, max(0, maxTorsoNarrowing))
    slouch = amount * min(0.25, max(0, maxSlouch))
    earDrop = amount * min(0.25, max(0, maxEarDrop))
  }

  private func smooth(_ start: Double, _ end: Double, _ position: Double) -> Double {
    let t = max(0, min(1, (position - start) / (end - start)))
    return t * t * (3 - 2 * t)
  }

  /// The collar stays attached to the neck while the belly narrows and the feet stay planted.
  func widthScale(at y: Double) -> Double {
    1 - narrowing * smooth(0.52, 0.77, y)
  }

  func headDrop(at y: Double) -> Double {
    slouch * (1 - smooth(0.47, 0.96, y))
  }

  func render(_ image: CGImage) -> CGImage {
    guard narrowing > 0 || slouch > 0 || earDrop > 0 else { return image }
    // Custom images may be camera resolution; these sprites are displayed at icon sizes.
    let rasterScale = min(1, 384 / Double(max(image.width, image.height)))
    let w = max(1, Int((Double(image.width) * rasterScale).rounded()))
    let h = max(1, Int((Double(image.height) * rasterScale).rounded()))
    let stride = w * 4
    let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: stride, space: space, bitmapInfo: info),
          let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return image }
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

    let ends = (0..<w).map { x in
      smooth(0.14, 0.43, abs((Double(x) + 0.5) / Double(w) - 0.5))
    }
    var output = Data(count: stride * h)
    output.withUnsafeMutableBytes { (target: UnsafeMutableRawBufferPointer) in
      let target = target.bindMemory(to: UInt8.self)
      for y in 0..<h {
        let v = (Double(y) + 0.5) / Double(h)
        let scale = widthScale(at: v)
        let shoulder = headDrop(at: v)
        let tips = earDrop * (1 - smooth(0.12, 0.46, v))
        for x in 0..<w {
          let u = (Double(x) + 0.5) / Double(w)
          let sourceX = ((u - 0.5 - shoulder * 0.16) / scale + 0.5) * Double(w) - 0.5
          let sourceY = (v - shoulder - ends[x] * tips) * Double(h) - 0.5
          guard sourceX >= 0, sourceX <= Double(w - 1),
                sourceY >= 0, sourceY <= Double(h - 1) else { continue }
          let x0 = Int(sourceX), y0 = Int(sourceY)
          let x1 = min(w - 1, x0 + 1), y1 = min(h - 1, y0 + 1)
          let dx = sourceX - Double(x0), dy = sourceY - Double(y0)
          let top = y0 * stride, bottom = y1 * stride, offset = y * stride + x * 4
          for channel in 0..<4 {
            let a = Double(bytes[top + x0 * 4 + channel])
            let b = Double(bytes[top + x1 * 4 + channel])
            let c = Double(bytes[bottom + x0 * 4 + channel])
            let d = Double(bytes[bottom + x1 * 4 + channel])
            let upper = a + (b - a) * dx, lower = c + (d - c) * dx
            target[offset + channel] = UInt8(clamping: Int((upper + (lower - upper) * dy).rounded()))
          }
        }
      }
    }
    guard let provider = CGDataProvider(data: output as CFData) else { return image }
    return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: stride,
                   space: space, bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider,
                   decode: nil, shouldInterpolate: true, intent: .defaultIntent) ?? image
  }
}
