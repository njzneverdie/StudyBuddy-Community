import AppKit

// Warp both neighboring drawings into the same pose before mixing their premultiplied colors.
private struct SpritePixels {
  let width: Int
  let height: Int
  let bytes: [UInt8]
  init?(_ url: URL) {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { return nil }
    let w = image.width
    let h = image.height
    var buffer = [UInt8](repeating: 0, count: w * h * 4)
    let success = buffer.withUnsafeMutableBytes { ptr -> Bool in
      guard
        let ctx = CGContext(
          data: ptr.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
          space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return false }
      ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
      return true
    }
    guard success else { return nil }
    width = w
    height = h
    bytes = buffer
  }
}

final class GrowingSprite {
  let resourceDirectory: URL?
  init(resourceDirectory: URL? = Bundle.main.resourceURL) {
    self.resourceDirectory = resourceDirectory
  }
  private var flows: [String: [Int8]] = [:]
  private var masters: [String: SpritePixels] = [:]
  private var cache: [String: NSImage] = [:]
  private var cachedLevel = -1
  func image(action: String, physique: Double, lowered: Double = 0) -> NSImage? {
    let level = Int((physique * 100).rounded())
    if level != cachedLevel {
      cache.removeAll()
      cachedLevel = level
    }
    let frame = action == "workout" ? Int((lowered * 8).rounded()) : 0
    let key = action + String(frame)
    if let image = cache[key] { return image }
    let stage = level / 100
    let fraction = Double(level % 100) / 100
    func master(_ n: Int) -> SpritePixels? {
      let name = "dog_\(n)_\(action)"
      if let hit = masters[name] { return hit }
      guard let url = resourceDirectory?.appendingPathComponent(name + ".png"),
        let pixels = SpritePixels(url)
      else { return nil }
      masters[name] = pixels
      return pixels
    }
    guard let a = master(stage) else { return nil }
    let b = fraction > 0 ? (master(stage + 1) ?? a) : a
    guard a.width == b.width, a.height == b.height else { return nil }
    let w = a.width
    let h = a.height
    func mix(_ l: Int, _ r: Int) -> Int { Int((Double(l) + (Double(r - l) * fraction)).rounded()) }
    var out = a.bytes
    if fraction > 0 {
      let name = "dog_\(stage)_\(action)"
      if flows[name] == nil, let url = resourceDirectory?.appendingPathComponent(name + ".flow"),
        let bytes = try? Data(contentsOf: url), bytes.count == 64 * 64 * 4
      {
        flows[name] = bytes.map { Int8(bitPattern: $0) }
      }
      if let field = flows[name] {
        func displacement(_ x: Double, _ y: Double, _ offset: Int) -> (Double, Double) {
          let gx = min(63, max(0, (x - 2) / 4))
          let gy = min(63, max(0, (y - 2) / 4))
          let left = Int(gx)
          let top = Int(gy)
          let right = min(63, left + 1)
          let bottom = min(63, top + 1)
          let u = gx - Double(left)
          let v = gy - Double(top)
          func component(_ c: Int) -> Double {
            let base = offset + c
            let tl = Double(field[base + (top * 64 + left) * 2])
            let tr = Double(field[base + (top * 64 + right) * 2])
            let bl = Double(field[base + (bottom * 64 + left) * 2])
            let br = Double(field[base + (bottom * 64 + right) * 2])
            return ((tl + (tr - tl) * u) * (1 - v) + (bl + (br - bl) * u) * v) / 3
          }
          return (component(0), component(1))
        }
        for y in 0..<h {
          for x in 0..<w {
            let px = Double(x)
            let py = Double(y)
            func index(_ t: Double, _ offset: Int) -> Int {
              var sx = px
              var sy = py
              for _ in 0..<2 {
                let d = displacement(sx, sy, offset)
                sx = px - t * d.0
                sy = py - t * d.1
              }
              return
                (min(h - 1, max(0, Int(sy.rounded()))) * w + min(w - 1, max(0, Int(sx.rounded()))))
                * 4
            }
            let ai = index(fraction, 0)
            let bi = index(1 - fraction, 64 * 64 * 2)
            for k in 0..<4 {
              out[(y * w + x) * 4 + k] = UInt8(mix(Int(a.bytes[ai + k]), Int(b.bytes[bi + k])))
            }
          }
        }
      }
    }
    if frame > 0 {
      let source = out
      func smooth(_ lo: Double, _ hi: Double, _ value: Double) -> Double {
        let t = min(1, max(0, (value - lo) / (hi - lo)))
        return t * t * (3 - 2 * t)
      }
      for y in 0..<h {
        let v = Double(y) / Double(h)
        let vertical = smooth(0.25, 0.49, v) * (1 - smooth(0.78, 1, v))
        for x in w / 2..<w {
          let hand = smooth(0.55, 0.82, Double(x) / Double(w)) * vertical
          let origin = max(0, y - Int((Double(h) * 0.14 * Double(frame) / 8 * hand).rounded()))
          for k in 0..<4 { out[(y * w + x) * 4 + k] = source[(origin * w + x) * 4 + k] }
        }
      }
    }
    guard let provider = CGDataProvider(data: Data(out) as CFData),
      let rendered = CGImage(
        width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    else { return nil }
    let image = NSImage(cgImage: rendered, size: NSSize(width: w, height: h))
    cache[key] = image
    return image
  }
}
