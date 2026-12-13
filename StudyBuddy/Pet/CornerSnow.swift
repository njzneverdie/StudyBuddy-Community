import SwiftUI

struct SnowSettings: Codable {
  var count: Int
  var leftEdge, fallSeconds, sway, opacity: Double
}

// The pet's existing timeline drives the field. Each flake follows its own repeating path.
struct CornerSnow: View {
  let settings: SnowSettings
  let time: TimeInterval
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private static let unitStar: Path = {
    var star = Path()
    for arm in 0..<6 {
      let a = Double(arm) * .pi / 3
      let tip = CGPoint(x: cos(a), y: sin(a))
      star.move(to: .zero)
      star.addLine(to: tip)
      let joint = CGPoint(x: tip.x * 0.52, y: tip.y * 0.52)
      for sign in [-1.0, 1.0] {
        star.move(to: joint)
        star.addLine(
          to: CGPoint(
            x: joint.x + 0.34 * cos(a + sign * 0.85),
            y: joint.y + 0.34 * sin(a + sign * 0.85)))
      }
    }
    return star
  }()

  var body: some View {
    Canvas { context, size in
      let seconds = reduceMotion ? 0 : time
      for index in 0..<settings.count {
        let n = Double(index + 1)
        let depth = (n * 0.618034).truncatingRemainder(dividingBy: 1)
        let lane = (n * 0.414214).truncatingRemainder(dividingBy: 1)
        let phase = (seconds * (0.78 + 0.44 * depth) / settings.fallSeconds + depth)
          .truncatingRemainder(dividingBy: 1)
        let edge = size.width * settings.leftEdge
        let x = edge + lane * (size.width - edge) + settings.sway * sin(phase * 2 * .pi + n)
        let y = size.height * phase
        var flake = context
        flake.opacity = settings.opacity * (0.65 + depth * 0.35) * min(1, min(phase, 1 - phase) * 9)
        flake.translateBy(x: x, y: y)
        let radius = 1.2 + depth * 3.3
        if index.isMultiple(of: 3) {
          flake.rotate(by: .radians(n + phase * .pi))
          let star = Self.unitStar.applying(CGAffineTransform(scaleX: radius, y: radius))
          flake.stroke(
            star, with: .color(.indigo.opacity(0.34)),
            style: StrokeStyle(lineWidth: 1.9, lineCap: .round))
          flake.stroke(
            star, with: .color(.white), style: StrokeStyle(lineWidth: 1, lineCap: .round))
        } else {
          let r = radius * 0.48
          let dot = Path(ellipseIn: CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r))
          flake.fill(dot, with: .color(Color(red: 0.91, green: 0.96, blue: 1)))
          flake.stroke(dot, with: .color(.indigo.opacity(0.3)), lineWidth: 0.55)
        }
      }
    }.allowsHitTesting(false).accessibilityHidden(true)
  }
}
