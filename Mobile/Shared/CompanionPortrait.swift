import SwiftUI
import UIKit

struct CompanionPortrait: View {
  let values: CompanionSnapshot.Values?
  var face: FocusFace = .calm
  var action: String?
  private static let portraits: NSCache<NSString, UIImage> = {
    let cache = NSCache<NSString, UIImage>()
    cache.totalCostLimit = PhoneRules.shared.posture.cacheBytes
    return cache
  }()

  var sprite: UIImage? {
    let stage = values?.stage ?? 1
    let action = action ?? (face == .calm && values?.sick == true ? "sick" : face.sprite)
    let resource = "dog_\(stage)_\(action)"
    let thinness = values?.thinness ?? 0
    let key = "\(resource):\(thinness)" as NSString
    if let cached = Self.portraits.object(forKey: key) { return cached }
    guard let url = Bundle.main.url(forResource: resource, withExtension: "png"),
          let asset = UIImage(contentsOfFile: url.path) else { return nil }
    let result: UIImage
    if thinness > 0, let original = asset.cgImage {
      let shape = PhoneRules.shared.posture
      let posture = PetPosture(thinness: thinness, maxTorsoNarrowing: shape.maxTorsoNarrowing,
                               maxSlouch: shape.maxSlouch, maxEarDrop: shape.maxEarDrop)
      result = UIImage(cgImage: posture.render(original), scale: asset.scale, orientation: asset.imageOrientation)
    } else {
      result = asset
    }
    Self.portraits.setObject(result, forKey: key, cost: (result.cgImage?.bytesPerRow ?? 0) * (result.cgImage?.height ?? 0))
    return result
  }

  var body: some View {
    if let sprite {
      Image(uiImage: sprite).resizable().scaledToFit()
    } else {
      Image(systemName: face == .calm && values?.sick != true ? "pawprint.fill" : "face.dashed")
        .resizable().scaledToFit()
        .scaleEffect(x: 1 - (values?.thinness ?? 0) * PhoneRules.shared.posture.maxTorsoNarrowing,
                     y: 1, anchor: .bottom)
    }
  }
}
