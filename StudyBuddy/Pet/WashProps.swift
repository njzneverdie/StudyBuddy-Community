import SwiftUI

/// Bathroom props share the idle sprite's square artboard and mirror with its muzzle.
struct WashProps: View {
  let action: WashAction
  let phase: Double
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Canvas { context, size in
      var g = context
      g.scaleBy(x: size.width / 100, y: size.height / 100)
      let mint = Color(red: 0.51, green: 0.85, blue: 0.79)
      let deep = Color(red: 0.18, green: 0.37, blue: 0.41)
      let water = Color(red: 0.45, green: 0.82, blue: 1)
      let towel = Color(red: 0.99, green: 0.72, blue: 0.58)
      let clock = reduceMotion ? 0.25 : phase
      let wave = sin(clock * 2 * .pi)
      func stroke(_ points: [CGPoint], _ color: Color, _ width: Double) {
        var path = Path()
        path.addLines(points)
        g.stroke(path, with: .color(color),
                 style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
      }
      func dot(_ x: Double, _ y: Double, _ r: Double, _ color: Color) {
        g.fill(Path(ellipseIn: CGRect(x: x-r, y: y-r, width: r*2, height: r*2)), with: .color(color))
      }
      func rounded(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ r: Double, _ color: Color) {
        g.fill(Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: r), with: .color(color))
      }
      func bubble(_ x: Double, _ y: Double, _ r: Double) {
        dot(x, y, r, water.opacity(0.88))
        dot(x, y, r * 0.75, .white.opacity(0.92))
      }
      switch action {
      case .brush:
        let x = 64 + wave * 3, y = 65 + wave
        stroke([.init(x: x-17, y: y+12), .init(x: x, y: y+1)], deep, 4)
        stroke([.init(x: x-17, y: y+12), .init(x: x, y: y+1)], mint, 2.6)
        rounded(x-1, y-2, 9, 4, 1.5, .white)
        rounded(x-1, y+1, 10, 2, 1, mint)
        for n in 0..<3 { bubble(x+Double(n)*2.8, y-2-abs(wave)*1.5, 1.8) }
      case .washFace:
        let x = 47 + wave * 3, y = 59 - wave * 5
        rounded(x, y, 20, 15, 3, deep)
        rounded(x+0.8, y+0.8, 18.4, 13.4, 2.4, towel)
        stroke([.init(x: x+3, y: y+10), .init(x: x+16, y: y+10)], .white, 1.3)
        for n in 0..<3 { dot(72+Double(n)*2.5, y+6+Double(n)*3, 1.2, water) }
      case .shower:
        stroke([.init(x: 11, y: 72), .init(x: 11, y: 15), .init(x: 15, y: 11),
                .init(x: 29, y: 11), .init(x: 33, y: 16)], deep, 3)
        stroke([.init(x: 28, y: 19), .init(x: 37, y: 15)], mint, 5)
        for n in 0..<11 {
          let i = Double(n)
          let fall = (clock * 0.9 + i * 0.27).truncatingRemainder(dividingBy: 1)
          let x = 30 + Double(n % 4) * 2.5 + fall * (15 + Double(n % 3) * 5)
          let y = 20 + fall * 45
          stroke([.init(x: x, y: y), .init(x: x+1.3, y: y+3)], water.opacity(0.88), 1.5)
        }
        rounded(20, 89, 5, 8, 2, deep)
        rounded(77, 89, 5, 8, 2, deep)
        rounded(10, 73, 81, 20, 9, deep)
        rounded(11, 74, 79, 17, 8, mint)
        for n in 0..<12 { bubble(14+Double(n)*6.6, 74+sin(Double(n)+wave)*1.7, 3.7) }
        rounded(8, 75, 85, 4, 2, .white)
        for n in 0..<3 {
          let f = (clock * 0.35 + Double(n)/3).truncatingRemainder(dividingBy: 1)
          bubble(78+Double(n)*3+wave*1.5, 71-f*20, 2-f*0.7)
        }
      }
    }.accessibilityHidden(true)
  }
}
