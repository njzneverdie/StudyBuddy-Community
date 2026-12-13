import SwiftUI

struct BedtimeBlanketOverlay: View {
  @ObservedObject var b: Buddy
  let date: Date

  var body: some View {
    let scene = b.bedtimeScene(at: date)
    if scene == .covered {
      let width = b.c.petSize * b.c.bedtime.spreadWidth
      let height = b.c.petSize * b.c.bedtime.spreadHeight
      blanket(folded: false)
        .frame(width: width, height: height)
        .position(x: b.x, y: b.c.height - height / 2)
        .allowsHitTesting(false)
    } else if scene == .offered, let rect = b.bedtimeBlanketHitRect(at: date) {
      blanket(folded: true)
        .frame(width: rect.width, height: rect.height)
        .position(x: rect.midX, y: b.c.height - rect.midY)
        .allowsHitTesting(false)
    }
  }

  private func blanket(folded: Bool) -> some View {
    Canvas { context, size in
      let w = size.width, h = size.height
      let cloth = CGRect(x: w * 0.04, y: h * (folded ? 0.18 : 0.03), width: w * 0.92, height: h * (folded ? 0.73 : 0.94))
      let edge = Color(red: 0.28, green: 0.24, blue: 0.44)
      let lavender = Color(red: 0.70, green: 0.64, blue: 0.86)
      let thread = Color(red: 1, green: 0.92, blue: 0.75)
      let quilt = Path(roundedRect: cloth, cornerRadius: h * 0.22)
      context.fill(quilt, with: .color(lavender))
      context.stroke(quilt, with: .color(edge), lineWidth: h * 0.055)
      if folded {
        let hem = CGRect(x: cloth.minX + w * 0.06, y: cloth.midY + h * 0.05, width: w * 0.80, height: h * 0.18)
        let fold = Path(roundedRect: hem, cornerRadius: h * 0.08)
        context.fill(fold, with: .color(thread))
        context.stroke(fold, with: .color(edge), lineWidth: h * 0.035)
      }
      for ratio in [0.24, 0.5, 0.76] {
        let mid = CGPoint(x: w * ratio, y: h * (folded ? 0.40 : (ratio == 0.5 ? 0.58 : 0.38)))
        let radius = h * 0.12
        var star = Path()
        star.move(to: CGPoint(x: mid.x, y: mid.y - radius))
        star.addLine(to: CGPoint(x: mid.x + radius * 0.68, y: mid.y))
        star.addLine(to: CGPoint(x: mid.x, y: mid.y + radius))
        star.addLine(to: CGPoint(x: mid.x - radius * 0.68, y: mid.y))
        star.closeSubpath()
        context.fill(star, with: .color(thread))
      }
    }
    .accessibilityLabel(folded ? "小毯子，點一下幫吉娃娃蓋被" : "吉娃娃蓋著小毯子")
  }
}
