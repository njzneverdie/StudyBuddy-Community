import SwiftUI

/// A small articulated figure. Points are in the drawing's 154 × 112 artboard.
struct ExerciseView: View {
  let move: Exercise
  let phase: Double
  let physique: Double
  var kit: GymKit?
  var posture: PetPosture = .healthy
  private static let head = Bundle.main.url(forResource: "exercise_head", withExtension: "png")
    .flatMap { PetArtwork(contentsOfFile: $0.path) }

  var body: some View {
    Canvas { source, size in
      var ctx = source
      ctx.scaleBy(x: size.width / 154, y: size.height / 112)
      let u = (1 - cos(phase * 2 * Double.pi)) / 2
      let ink = Color(red: 0.26, green: 0.22, blue: 0.22)
      let ivory = Color(red: 0.97, green: 0.92, blue: 0.86)
      let far = Color(red: 0.84, green: 0.77, blue: 0.70)
      let metal = Color(red: 0.25, green: 0.34, blue: 0.45)
      let pad = Color(red: 0.27, green: 0.44, blue: 0.45)
      func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }
      func line(_ points: [CGPoint], _ color: Color, _ width: Double) {
        var path = Path()
        path.addLines(points)
        ctx.stroke(
          path, with: .color(color),
          style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
      }
      func limb(_ points: [CGPoint], _ width: Double, _ color: Color) {
        line(points, ink, width + 2)
        line(points, color, width)
      }
      func oval(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ color: Color) {
        let path = Path(ellipseIn: CGRect(x: x - w / 2, y: y - h / 2, width: w, height: h))
        ctx.fill(path, with: .color(color))
        ctx.stroke(path, with: .color(ink), lineWidth: 1.2)
      }
      func weight(_ at: CGPoint, _ angle: Double = 0) {
        func end(_ d: Double, _ h: Double) -> CGPoint {
          p(at.x + cos(angle) * d - sin(angle) * h, at.y + sin(angle) * d + cos(angle) * h)
        }
        line([end(-7, 0), end(7, 0)], metal, 3)
        for side in [-7.0, 7.0] {
          line([end(side, -4), end(side, 4)], ink, 5)
          line([end(side, -3), end(side, 3)], metal, 3)
        }
      }
      func head(_ center: CGPoint, _ angle: Double, _ w: Double) {
        var g = ctx
        g.translateBy(x: center.x, y: center.y)
        g.rotate(by: .degrees(angle))
        if let image = Self.head {
          g.draw(
            Image(petArtwork: image), in: CGRect(x: -w / 2, y: -w * 0.35, width: w, height: w * 0.70))
        } else {
          g.scaleBy(x: w, y: w)
          func fillShape(_ shape: Path, _ color: Color, outline: Bool = true) {
            g.fill(shape, with: .color(color))
            if outline { g.stroke(shape, with: .color(ink), lineWidth: 0.017) }
          }
          func disc(_ x: Double, _ y: Double, _ width: Double, _ height: Double) -> Path {
            Path(ellipseIn: CGRect(x: x - width / 2, y: y - height / 2, width: width, height: height))
          }
          for side in [-1.0, 1.0] {
            var ear = Path()
            ear.move(to: p(side * 0.15, -0.19))
            ear.addQuadCurve(to: p(side * 0.44, -0.30), control: p(side * 0.34, -0.36))
            ear.addQuadCurve(to: p(side * 0.31, -0.035), control: p(side * 0.43, -0.16))
            ear.closeSubpath()
            fillShape(ear, ivory)
          }
          fillShape(disc(0, -0.005, 0.69, 0.51), ivory)
          for side in [-1.0, 1.0] {
            fillShape(disc(side * 0.22, 0.07, 0.16, 0.17), .white)
            fillShape(disc(side * 0.25, 0.08, 0.07, 0.10), ink, outline: false)
          }
          fillShape(disc(0, 0.20, 0.11, 0.065), ink, outline: false)
        }
      }
      let mass = min(4, max(0, physique - 1))
      let lying = move == .bench || move == .fly
      let dip = move == .squat ? (1 - u) * 6 : 0
      let lean = move == .row
      let belly = lying ? p(81, 71) : p(76, 79 + dip)
      let bellyWidth = ((lying ? 46.0 : 41.0) + mass) * (lying ? 1 : posture.widthScale(at: 0.8))
      let bellyHeight = lying ? 29 * posture.widthScale(at: 0.8) : 37.0 - dip * 0.35
      let shoulder = lying ? p(71, 65) : p(lean ? 80 : 76, 71 + dip)
      if lying {
        line([p(37, 86), p(33, 102)], metal, 5)
        line([p(105, 86), p(109, 102)], metal, 5)
        limb([p(28, 86), p(108, 86)], 7, pad)
        oval(101, 77, 13, 10, far)
        oval(103, 82, 13, 10, ivory)
      } else {
        oval(63 - dip * 0.22, 98, 14, 10, far)
        oval(90 + dip * 0.22, 98, 14, 10, ivory)
      }
      oval(belly.x, belly.y, bellyWidth, bellyHeight, ivory)
      if let kit {
        var cloth = ctx
        cloth.translateBy(x: belly.x, y: belly.y)
        if lying { cloth.rotate(by: .degrees(-90)) }
        cloth.scaleBy(x: (lying ? bellyHeight : bellyWidth) / 40, y: (lying ? bellyWidth : bellyHeight) / 36)
        cloth.clip(to: Path(ellipseIn: CGRect(x: -20, y: -18, width: 40, height: 36)))
        let dye = Color(petHex: kit.fabric), binding = Color(petHex: kit.trim)
        func panel(_ points: [CGPoint], _ color: Color) {
          var shape = Path()
          shape.addLines(points)
          shape.closeSubpath()
          cloth.fill(shape, with: .color(color))
        }
        func stitch(_ points: [CGPoint], _ width: Double) {
          var shape = Path()
          shape.addLines(points)
          cloth.stroke(shape, with: .color(binding), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
        }
        switch kit.cut {
        case .track:
          panel([p(-21,-18),p(21,-18),p(21,11),p(0,15),p(-21,11)],dye)
          stitch([p(-19,-9),p(-10,-4),p(0,0),p(10,-4),p(19,-9)],2.4)
          stitch([p(0,-15),p(0,14)],1.5)
        case .jersey:
          panel([p(-12,-18),p(-7,-18),p(0,-10),p(7,-18),p(12,-18),p(11,-6),p(19,-1),
                 p(19,10),p(0,14),p(-19,10),p(-19,-1),p(-11,-6)],dye)
          stitch([p(-8,-16),p(0,-9),p(8,-16)],1.8)
          stitch([p(-4,-3),p(4,-3),p(-1,6)],2.4)
          stitch([p(-17,9),p(0,12),p(17,9)],1.4)
        case .singlet:
          panel([p(-13,-18),p(-8,-18),p(-5,-4),p(5,-4),p(8,-18),p(13,-18),p(12,-1),
                 p(18,8),p(20,19),p(-20,19),p(-18,8),p(-12,-1)],dye)
          stitch([p(-11,-16),p(-8,-2),p(-1,2),p(8,-2),p(11,-16)],1.8)
          stitch([p(-18,9),p(0,6),p(18,9)],2)
        }
      } else if mass > 0.4 {
        let chest = Path { path in
          path.move(to: p(belly.x - 9, belly.y - 5))
          path.addQuadCurve(to: p(belly.x + 8, belly.y - 5), control: p(belly.x, belly.y + mass))
        }
        ctx.stroke(chest, with: .color(far), lineWidth: 1 + mass * 0.25)
      }
      let headCenter = lying ? p(47, 64) : p(lean ? 85 : 76, 51 + dip + posture.slouch * 52)
      head(headCenter, (lying ? -48 : (lean ? 17 : 0)) + posture.earDrop * 65, 61)
      var hands: [CGPoint] = []
      for side in [-1.0, 1.0] {
        let s = p(shoulder.x + side * (lying ? 8 : 15 * posture.widthScale(at: 0.76)), shoulder.y)
        // Angles rotate two fixed-length segments, so no exercise can stretch a paw.
        func swing(_ start: Double, _ finish: Double) -> Double {
          (start + (finish - start) * u) * .pi / 180
        }
        let upper: Double
        let lower: Double
        switch move {
        case .bench:
          upper = swing(35, -62)
          lower = swing(-80, -104)
        case .fly:
          upper = swing(4, -70)
          lower = swing(-12, -110)
        case .curl:
          upper = swing(75, 65)
          lower = swing(64, -92)
        case .press:
          upper = swing(18, -65)
          lower = swing(-74, -92)
        case .lateral:
          upper = swing(69, -7)
          lower = swing(81, 2)
        case .row:
          upper = swing(77, 145)
          lower = swing(80, 38)
        case .squat:
          upper = swing(32, 20)
          lower = swing(-124, -135)
        case .triceps:
          upper = swing(-50, -53)
          lower = swing(62, -77)
        }
        let elbow = p(s.x + side * 8 * cos(upper), s.y + 8 * sin(upper))
        let hand = p(elbow.x + side * 7 * cos(lower), elbow.y + 7 * sin(lower))
        hands.append(hand)
        limb([s, elbow, hand], 6.6 + mass * 0.55, side < 0 ? far : ivory)
        if let kit, kit.cut == .track {
          let cuff = p(s.x + (elbow.x-s.x)*0.68, s.y + (elbow.y-s.y)*0.68)
          line([s, cuff], Color(petHex: kit.fabric), 6.6 + mass * 0.55)
        }
        oval(hand.x, hand.y, 8 + mass * 0.3, 7 + mass * 0.3, ivory)
        if move != .bench && move != .squat { weight(hand, side * 0.16) }
      }
      if move == .squat {
        let mid = p((hands[0].x + hands[1].x) / 2, hands[0].y)
        line([hands[0], hands[1]], metal, 2)
        oval(mid.x, mid.y + 4, 12, 10, metal)
      } else if move == .bench {
        let left = hands[0].x - 8
        let right = hands[1].x + 8
        let y = hands[0].y
        line([p(left, y), p(right, y)], metal, 3)
        for x in [left, right] {
          line([p(x, y - 5), p(x, y + 5)], ink, 5)
          line([p(x, y - 4), p(x, y + 4)], metal, 3)
        }
      }
    }.accessibilityHidden(true)
  }
}
