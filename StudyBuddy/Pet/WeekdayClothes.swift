import SwiftUI

extension Color {
  init(petHex hex: String) {
    let rgb = UInt32(hex, radix: 16) ?? 0
    self.init(red: Double(rgb >> 16) / 255, green: Double(rgb >> 8 & 255) / 255,
              blue: Double(rgb & 255) / 255)
  }
}

struct WeekdayClothes: View {
  let pin: OutfitPin?
  let outfit: WeekdayOutfit
  let action: String
  let physique: Double
  var posture: PetPosture = .healthy

  var body: some View {
    Canvas { context, size in
      var g = context
      g.scaleBy(x: size.width / 100, y: size.height / 100)
      let growth = max(0, min(4, physique - 1)) / 4
      // The belly moves under the muzzle in each painted pose.
      let origin: CGPoint
      switch action {
      case "sleep": origin = CGPoint(x: 51, y: 76)
      case "sick": origin = CGPoint(x: 31, y: 78)
      case "walk": origin = CGPoint(x: 51, y: 73)
      case "angry": origin = CGPoint(x: 47, y: 70)
      case "levelup": origin = CGPoint(x: 52, y: 68)
      case "idle", "frown", "eat": origin = CGPoint(x: 52, y: 74)
      default: return
      }
      let torsoHeight = origin.y / 100
      let taper = posture.widthScale(at: torsoHeight)
      g.translateBy(x: 50 + (origin.x - 50) * taper,
                    y: origin.y - 4 * growth + 100 * posture.headDrop(at: torsoHeight))
      g.scaleBy(x: taper, y: 1)
      g.scaleBy(x: 1 + 0.12 * growth, y: 1 + 0.20 * growth)
      if action == "sick" {
        g.rotate(by: .degrees(29))
        g.scaleBy(x: 0.60, y: 0.64)
      } else if action == "sleep" {
        g.scaleBy(x: 0.88, y: 0.80)
      }
      let fabric = Color(petHex: outfit.fabric), trim = Color(petHex: outfit.trim)
      let ink = Color(red: 0.27, green: 0.24, blue: 0.24)
      func path(_ pairs: [(Double, Double)], closed: Bool = false) -> Path {
        var p = Path()
        p.addLines(pairs.map { CGPoint(x: $0.0, y: $0.1) })
        if closed { p.closeSubpath() }
        return p
      }
      func fill(_ pairs: [(Double, Double)], _ color: Color) {
        g.fill(path(pairs, closed: true), with: .color(color))
      }
      func seam(_ pairs: [(Double, Double)], _ color: Color, _ w: Double = 1) {
        g.stroke(path(pairs), with: .color(color), style: StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round))
      }
      func dot(_ x: Double, _ y: Double, _ r: Double, _ color: Color) {
        g.fill(Path(ellipseIn: CGRect(x: x-r,y: y-r,width: 2*r,height: 2*r)), with: .color(color))
      }
      let coat = Path { p in
        p.move(to: .init(x: -13, y: -1))
        p.addQuadCurve(to: .init(x: 13, y: -1), control: .init(x: 0, y: 4))
        p.addQuadCurve(to: .init(x: 16, y: 16), control: .init(x: 18, y: 6))
        p.addQuadCurve(to: .init(x: -17, y: 16), control: .init(x: 0, y: 22))
        p.addQuadCurve(to: .init(x: -13, y: -1), control: .init(x: -16, y: 4))
        p.closeSubpath()
      }
      g.fill(coat, with: .color(outfit.style == .overalls ? trim : fabric))
      g.stroke(coat, with: .color(ink), lineWidth: 0.85)
      g.clip(to: coat)
      switch outfit.style {
      case .duffle:
        fill([(-14,-1),(-3,4),(-8,9),(-15,3)],trim)
        seam([(0,2),(0,19)], trim)
        for y in [7.0,13] {
          seam([(-7,y),(3,y)],trim,1.4)
          seam([(-4,y),(0,y)],Color(white: 0.94),2.7)
        }
      case .breton:
        for y in [4.0,9,14] { seam([(-18,y),(0,y+2),(18,y)],trim,2.3) }
        fill([(-10,-1),(-4,6),(1,2),(3,-1)],.red)
      case .apron:
        fill([(-18,-1),(-12,-1),(-6,7),(5,7),(10,-1),(18,-1),(18,22),(-18,22)],trim)
        fill([(-10,6),(7,6),(14,19),(-16,20)],fabric)
        seam([(-9,11),(0,12),(-1,16),(-8,16),(-9,11)],trim,1)
        dot(-5,13,1.5,trim)
      case .perfecto:
        fill([(-13,-1),(-2,2),(-6,11),(-14,4)],trim)
        seam([(-7,19),(8,1)], trim,1.8)
        seam([(-14,12),(-9,10)],trim,1.5)
        seam([(5,17),(12,14)],trim,1.5)
      case .western:
        fill([(-14,-1),(-2,4),(13,-1),(11,4),(0,9),(-13,4)],trim)
        for x in stride(from: -12.0, through: 12, by: 3) {
          let y = 7 - abs(x) * 0.22
          seam([(x,y),(x-0.8,y+5)],trim,1.4)
        }
        seam([(0,9),(0,19)],trim,1)
      case .knit:
        for x in [-11, 0, 11] {
          let a = Double(x)
          fill([(a-5,9),(a,3),(a+5,9),(a,15)], trim)
          seam([(a-6,5),(a+4,16)], fabric, 0.8)
        }
        seam([(-17,16),(0,19),(16,16)],trim,2)
      case .sailor:
        fill([(-16,-2),(15,-2),(11,5),(2,9),(-10,5)],trim)
        seam([(-13,0),(2,6),(12,1)],.white,1)
        fill([(1,7),(4,8),(3,16),(0,14)],.red)
        seam([(-17,16),(0,19),(17,16)],trim,2)
      case .overalls:
        fill([(-13,-1),(-8,0),(-7,7),(7,7),(9,-1),(13,-1),(12,10),(17,15),(17,21),(-18,21),(-18,14),(-11,10)],fabric)
        dot(-8,8,1.3,trim); dot(9,8,1.3,trim)
        seam([(-4,10),(5,10),(4,14),(0,15),(-4,13),(-4,10)],trim,0.9)
      case .varsity:
        fill([(-17,-1),(-9,0),(-12,12),(-18,11)],trim)
        fill([(11,-1),(18,2),(20,11),(15,11)],trim)
        seam([(0,1),(1,19)],trim,1.5)
        for y in [5.0,10,15] { dot(3,y,0.8,trim) }
        seam([(-8,5),(-5,11),(-2,5)],trim,1.8)
        seam([(-17,17),(1,20),(17,17)],trim,2)
      case .aloha:
        fill([(-10,-1),(-3,6),(1,1),(6,6),(12,-1)],trim)
        for (x,y) in [(-10.0,10.0),(6,12),(-1,16),(13,5)] {
          for n in 0..<5 {
            let a = Double(n) * .pi * 2/5
            dot(x+cos(a)*1.7,y+sin(a)*1.7,1.25,trim)
          }
          dot(x,y,0.9,.orange)
        }
      }
      let badge = CGRect(x: 3, y: 2.2, width: 10.5, height: 10.5)
      g.fill(Path(ellipseIn: badge), with: .color(Color(white: 0.98)))
      g.stroke(Path(ellipseIn: badge), with: .color(ink.opacity(0.8)), lineWidth: 0.7)
      guard let pin else { return }
      var mark = g.resolve(Image(systemName: pin.symbol))
      mark.shading = .color(Color(petHex: pin.color))
      g.draw(mark, in: badge.insetBy(dx: 1.7, dy: 1.7))
    }.accessibilityHidden(true)
  }
}
