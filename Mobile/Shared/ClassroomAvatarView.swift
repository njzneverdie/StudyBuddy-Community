import SwiftUI

// Clothes are drawn in the original 256-point sprite coordinate space, leaving its ears,
// eyes, paws and resting pose untouched. The same portrait appears on every device.
struct ClassroomAvatarView: View {
  let look: ClassroomLook
  var sprite: Image? = Self.bundledSprite

  private static let bundledSprite: Image? = {
    guard let url = Bundle.main.url(forResource: "dog_1_idle", withExtension: "png") else { return nil }
    #if os(macOS)
    return NSImage(contentsOf: url).map { Image(nsImage: $0) }
    #else
    return UIImage(contentsOfFile: url.path).map { Image(uiImage: $0) }
    #endif
  }()

  static func furColor(_ fur: String) -> Color {
    switch fur {
    case "cocoa": return Color(red: 0.73, green: 0.53, blue: 0.42)
    case "honey": return Color(red: 1, green: 0.79, blue: 0.51)
    default: return .white
    }
  }

  var body: some View {
    ZStack {
      if let sprite {
        sprite.resizable().interpolation(.high).colorMultiply(Self.furColor(look.fur))
      } else {
        Image(systemName: "dog.fill").resizable().scaledToFit()
          .foregroundStyle(Self.furColor(look.fur).shadow(.drop(color: .brown, radius: 1)))
          .padding()
      }
      if look.outfit != "natural" {
        Canvas { ctx, size in
          ctx.scaleBy(x: size.width / 256, y: size.height / 256)
          let blue = Color(red: 0.20, green: 0.42, blue: 0.61)
          let sage = Color(red: 0.30, green: 0.56, blue: 0.52)
          let gold = Color(red: 0.99, green: 0.81, blue: 0.43)
          let rim = Color(red: 0.25, green: 0.23, blue: 0.23)
          func cloth(_ path: Path, _ fill: Color) {
            ctx.fill(path, with: .color(fill))
            ctx.stroke(path, with: .color(rim), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
          }
          func polygon(_ points: [CGPoint]) -> Path {
            Path { p in p.addLines(points); p.closeSubpath() }
          }
          if look.outfit == "scarf" {
            let red = Color(red: 0.78, green: 0.31, blue: 0.26)
            cloth(polygon([.init(x: 108,y: 182), .init(x: 123,y: 186), .init(x: 112,y: 215),
                           .init(x: 105,y: 211), .init(x: 99,y: 212)]), red)
            cloth(Path { p in
              p.move(to: .init(x: 93,y: 172)); p.addQuadCurve(to: .init(x: 178,y: 182), control: .init(x: 135,y: 196))
              p.addLine(to: .init(x: 175,y: 194)); p.addQuadCurve(to: .init(x: 91,y: 183), control: .init(x: 134,y: 209)); p.closeSubpath()
            }, red)
            ctx.stroke(Path { p in p.move(to: .init(x: 103,y: 204)); p.addLine(to: .init(x: 114,y: 208)) },
                       with: .color(gold), lineWidth: 3)
          } else if look.outfit == "hoodie" || look.outfit == "jersey" {
            let hoodie = look.outfit == "hoodie", material = hoodie ? sage : blue
            cloth(Path { p in
              p.move(to: .init(x: 96,y: 183)); p.addQuadCurve(to: .init(x: 169,y: 185), control: .init(x: 132,y: 202))
              p.addQuadCurve(to: .init(x: 181,y: 207), control: .init(x: 178,y: 191))
              p.addLine(to: .init(x: 170,y: 210)); p.addLine(to: .init(x: 171,y: 232))
              p.addQuadCurve(to: .init(x: 99,y: 232), control: .init(x: 130,y: 250))
              p.addLine(to: .init(x: 98,y: 212)); p.addLine(to: .init(x: 81,y: 207))
              p.addQuadCurve(to: .init(x: 96,y: 183), control: .init(x: 85,y: 192)); p.closeSubpath()
            }, material)
            if hoodie {
              cloth(Path { p in
                p.move(to: .init(x: 91,y: 169)); p.addQuadCurve(to: .init(x: 151,y: 189), control: .init(x: 119,y: 191))
                p.addLine(to: .init(x: 137,y: 199)); p.addQuadCurve(to: .init(x: 86,y: 181), control: .init(x: 104,y: 197)); p.closeSubpath()
              }, sage)
              ctx.stroke(Path { p in p.move(to: .init(x: 136,y: 197)); p.addLine(to: .init(x: 133,y: 210))
                p.move(to: .init(x: 145,y: 194)); p.addLine(to: .init(x: 146,y: 207)) },
                         with: .color(.white), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            } else {
              ctx.stroke(Path { p in p.move(to: .init(x: 98,y: 184))
                p.addQuadCurve(to: .init(x: 168,y: 186), control: .init(x: 133,y: 209)) }, with: .color(gold), lineWidth: 5)
              ctx.fill(polygon([.init(x: 160,y: 198), .init(x: 169,y: 200), .init(x: 167,y: 208), .init(x: 161,y: 210), .init(x: 157,y: 204)]), with: .color(gold))
            }
          }
        }
      }
    }
    .aspectRatio(1, contentMode: .fit)
    .accessibilityHidden(true)
  }
}
