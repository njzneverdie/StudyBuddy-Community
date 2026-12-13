import SwiftUI

struct LoungeView: View {
  let juice: Juice
  let sprite: PetArtwork?
  let phase: Double
  var outfit: WeekdayOutfit?
  var pin: OutfitPin?
  var physique = 1.0
  var posture: PetPosture = .healthy
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Canvas { context, size in
      var g = context
      g.scaleBy(x: size.width / 180, y: size.height / 108)
      let sip = reduceMotion ? 0.45 : pow((1-cos(phase * 2 * .pi))/2, 3)
      let wood = Color(red: 0.52, green: 0.34, blue: 0.21)
      let teal = Color(red: 0.21, green: 0.53, blue: 0.54)
      let cream = Color(red: 1, green: 0.93, blue: 0.77)
      let gold = Color(red: 1, green: 0.76, blue: 0.27)
      func path(_ points: [(Double, Double)], close: Bool = false) -> Path {
        var p = Path()
        p.addLines(points.map { CGPoint(x: $0.0,y: $0.1) })
        if close { p.closeSubpath() }
        return p
      }
      func stroke(_ ps: [(Double, Double)], _ color: Color, _ width: Double) {
        g.stroke(path(ps), with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
      }
      func disc(_ x: Double, _ y: Double, _ r: Double, _ color: Color) {
        g.fill(Path(ellipseIn: CGRect(x: x-r, y: y-r, width: 2*r, height: 2*r)), with: .color(color))
      }
      for n in 0..<10 {
        let a = Double(n) * .pi/5
        stroke([(148+cos(a)*17,23+sin(a)*17),(148+cos(a)*21,23+sin(a)*21)],gold,2.8)
      }
      disc(148,23,13.5,gold); disc(145,20,9,.yellow.opacity(0.34))
      stroke([(55,74),(112,101)],wood,3.5)
      stroke([(120,79),(70,101)],wood,3.5)
      let fabric = [(40.0,40.0),(47,35),(81,65),(139,69),(136,78),(76,76)]
      g.fill(path(fabric,close:true), with:.color(teal))
      for n in 0..<5 {
        let x = Double(n)*6
        stroke([(47+x,39+x*0.88),(44+x,44+x*0.88)],cream,2.7)
      }
      for x in stride(from: 83.0, through: 134, by: 9) {
        stroke([(x,67+(x-83)*0.064),(x-2,75+(x-83)*0.052)],cream,3)
      }
      stroke([(39,39),(76,77),(137,79)],wood,3.8)
      var dog = g
      dog.translateBy(x: 85, y: 59 - sip)
      dog.rotate(by: .degrees(-48 + sip*2))
      let frame = CGRect(x: -42, y: -54, width: 75, height: 75)
      if let sprite { dog.draw(Image(petArtwork: sprite), in: frame) }
      else {
        var fallback = dog
        fallback.scaleBy(x: posture.widthScale(at: 0.8), y: 1 - posture.slouch)
        fallback.draw(Text("🐕").font(.system(size: 43)), at: .zero)
      }
      if let garment = dog.resolveSymbol(id: "outfit") { dog.draw(garment, in: frame) }
      let cx = 108 - sip*10, cy = 68 - sip*11
      let glass = [(cx-6,cy-9),(cx+6,cy-9),(cx+4,cy+6),(cx-4,cy+6)]
      g.fill(path(glass,close:true), with:.color(.white))
      g.fill(path([(cx-5,cy-5),(cx+5,cy-5),(cx+3,cy+5),(cx-3,cy+5)],close:true), with:.color(Color(petHex: juice.color)))
      g.stroke(path(glass,close:true), with:.color(teal),lineWidth:1)
      g.draw(Text(juice.symbol).font(.system(size: 10)), at: CGPoint(x: cx+6, y: cy-10))
      stroke([(cx-1,cy-4),(cx-3,cy-12),(cx-10,cy-8)],teal,1.5)
      disc(cx-5,cy,2.8,cream)
    } symbols: {
      if let outfit {
        WeekdayClothes(pin: pin, outfit: outfit, action: "idle", physique: physique, posture: posture)
          .frame(width: 100, height: 100).tag("outfit")
      }
    }.accessibilityLabel("吉娃娃躺在躺椅上曬太陽、喝\(juice.name)")
  }
}
