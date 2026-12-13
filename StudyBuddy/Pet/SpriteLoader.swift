import AppKit

final class SpriteLoader {
  let builtIn = GrowingSprite()
  lazy var visitorPortrait = builtIn.image(action: "idle", physique: 1)
  let folder: URL
  private var cachedPosture = PetPosture.healthy
  private let conditionedSprites = NSCache<NSImage, NSImage>()
  private var images: [String: NSImage] = [:]
  init(_ c: Config, directory: URL) throws {
    conditionedSprites.totalCostLimit = 8 * 1024 * 1024
    folder = directory.appendingPathComponent("Assets")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for stage in 1...c.stages.count {
      for (action, count) in c.frames {
        for index in 1...count {
          let key = String(format: "stage%d/%@_%02d", stage, action, index)
          images[key] = NSImage(contentsOf: folder.appendingPathComponent(key + ".png"))
        }
      }
    }
    for item in ["bench"] + c.rewards.keys.map({ "food_" + $0 }) {
      images[item] = NSImage(contentsOf: folder.appendingPathComponent("items/" + item + ".png"))
    }
  }
  func sprite(stage: Int, action: String, index: Int) -> NSImage? {
    let name = String(format: "/%@_%02d", action, index)
    return images["stage\(stage)" + name] ?? images["stage1" + name]
  }
  func conditioned(_ source: NSImage, posture: PetPosture) -> NSImage {
    guard posture != .healthy else { return source }
    if cachedPosture != posture {
      conditionedSprites.removeAllObjects()
      cachedPosture = posture
    }
    if let cached = conditionedSprites.object(forKey: source) { return cached }
    guard let pixels = source.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return source }
    let result = posture.render(pixels)
    let image = NSImage(cgImage: result, size: source.size)
    conditionedSprites.setObject(image, forKey: source, cost: result.bytesPerRow * result.height)
    return image
  }
  func item(_ key: String) -> NSImage? { images[key] }
}
