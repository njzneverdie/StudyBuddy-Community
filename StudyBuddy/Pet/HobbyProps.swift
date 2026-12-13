import SwiftUI

/// The work surface is drawn in front of the original dressed pet; handles meet its short forepaw.
struct HobbySceneView<Pet: View>: View {
  let action: HobbyAction
  let item: String
  let progress: Double
  @ViewBuilder let pet: () -> Pet
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    GeometryReader { geo in
      let w = geo.size.width, h = geo.size.height
      let scale = min(w / 160, h / 108)
      let elapsed = min(1, max(0, progress))
      let phase = reduceMotion ? 0.38 : elapsed
      let wave = sin(phase * .pi * 12)
      ZStack(alignment: .topLeading) {
        pet().frame(width: scale * 92, height: scale * 92)
          .rotationEffect(.degrees(wave * 1.8), anchor: .bottom)
          .offset(x: scale * 4, y: scale * (7 + abs(wave) * 0.8))
        Canvas { source, _ in
          var ctx = source
          ctx.scaleBy(x: scale, y: scale)
          let tools = HobbyDrawing(g:ctx, wave:wave, phase:phase, progress:elapsed)
          tools.draw(action, item: item)
        }
      }
      .frame(width: 160 * scale, height: 108 * scale)
      .position(x: w / 2, y: h / 2)
    }
  }
}

private struct HobbyDrawing {
  var g: GraphicsContext
  let wave, phase, progress: Double
  let ink = Color(petHex: "423B3B"), wood = Color(petHex: "B47B54")
  let lightWood = Color(petHex: "E9C493"), mint = Color(petHex: "84B7AC")
  let blue = Color(petHex: "5D94AD"), clay = Color(petHex: "C77E69")
  let gold = Color(petHex: "E6AD52"), leaf = Color(petHex: "5C975C")
  let ivory = Color(petHex: "F7EFDA"), rose = Color(petHex: "DC918A")

  func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x:x,y:y) }
  func stroke(_ points: [CGPoint], _ color: Color, _ width: Double) {
    var path = Path(); path.addLines(points)
    g.stroke(path, with:.color(color), style:StrokeStyle(lineWidth:width,lineCap:.round,lineJoin:.round))
  }
  func curve(_ from: CGPoint, _ control: CGPoint, _ to: CGPoint, _ color: Color, _ width: Double) {
    var path = Path(); path.move(to: from); path.addQuadCurve(to: to, control: control)
    g.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round))
  }
  func fill(_ points: [CGPoint], _ color: Color) {
    var path = Path(); path.addLines(points); path.closeSubpath()
    g.fill(path,with:.color(color)); g.stroke(path,with:.color(ink),lineWidth:1)
  }
  func oval(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ color: Color, border: Bool = false) {
    let path = Path(ellipseIn:CGRect(x:x-w/2,y:y-h/2,width:w,height:h))
    g.fill(path,with:.color(color))
    if border { g.stroke(path,with:.color(ink),lineWidth:1) }
  }
  func box(_ x: Double,_ y: Double,_ w: Double,_ h: Double,_ r: Double,_ color: Color) {
    let path = Path(roundedRect: CGRect(x:x,y:y,width:w,height:h),cornerRadius:r)
    g.fill(path,with:.color(color)); g.stroke(path,with:.color(ink),lineWidth:1)
  }
  func symbol(_ text: String,_ x: Double,_ y: Double,_ size: Double) {
    g.draw(Text(verbatim: text).font(.system(size:size)), at:p(x,y))
  }
  func table() {
    box(85,82,5,18,1,wood); box(137,82,5,18,1,wood)
    box(80,78,67,7,2,lightWood)
  }
  func draw(_ action: HobbyAction, item: String) {
    switch action {
    case .cooking:
      table()
      box(91,70,43,8,2,blue); oval(125,74,3,3,ivory)
      stroke([p(65,80 + wave),p(98,65 - wave * 2)],ink,3.8)
      let y = 66 - wave * 2
      var pan = g
      pan.translateBy(x:112,y:y); pan.rotate(by:.degrees(wave * 7))
      pan.fill(Path(ellipseIn:CGRect(x:-17,y:-4,width:34,height:11)),with:.color(ink))
      pan.fill(Path(ellipseIn:CGRect(x:-17,y:-5,width:34,height:8)),with:.color(Color(petHex:"637274")))
      let toss = pow(max(0,wave),1.2)*15
      oval(107,y-3-toss,5,4,rose); oval(115,y-4-toss*0.75,6,3,leaf)
      oval(119,y-3-toss,4,4,gold)
    case .baking:
      table()
      box(128,65,9,12,2,ivory); box(126,62,13,4,1,wood)
      let bowl = Path { path in
        path.move(to:p(87,62)); path.addQuadCurve(to:p(123,62),control:p(103,94)); path.closeSubpath()
      }
      g.fill(bowl,with:.color(mint)); g.stroke(bowl,with:.color(ink),lineWidth:1.2)
      oval(105,62,36,7,ivory,border:true)
      let whisk = p(104 + wave*4,62)
      stroke([p(65,80+wave),whisk],wood,2.6)
      oval(whisk.x,whisk.y,8,4,lightWood,border:true)
      curve(p(whisk.x-3,whisk.y),p(whisk.x,whisk.y-2),p(whisk.x+3,whisk.y),ivory,1)
      if progress > 0.75 { symbol(item,133,58,14) }
    case .flowers, .herbs, .fruit:
      fill([p(91,75),p(125,75),p(121,97),p(95,97)],clay)
      box(88,72,40,6,2,clay); oval(108,73,34,5,wood)
      let top = 68 - 18 * progress
      curve(p(108,72),p(108+wave,58),p(108+wave,top),leaf,2.8)
      oval(103,top+5,11,5,leaf); oval(113,top+7,11,5,leaf)
      if action == .flowers {
        for i in 0..<5 {
          let a = Double(i) * 2 * .pi/5
          oval(109+cos(a)*5,top+sin(a)*5,7,7,rose)
        }
        oval(109,top,5,5,gold)
      } else if action == .fruit {
        oval(108,top-2,21,16,leaf); oval(102,top+3,10,10,leaf)
        oval(111,top+1,5,6,rose); oval(103,top-3,5,5,gold)
      } else {
        for i in 0..<3 {
          let y = top + Double(i)*4
          oval(105,y,10,4,mint); oval(112,y+1,10,4,leaf)
        }
      }
      // Water leaves the spout in the same arc as the tilting can.
      box(65,71+wave,14,12,3,mint)
      stroke([p(78,74+wave),p(87,68+wave),p(89,68+wave)],blue,3)
      curve(p(66,71+wave),p(58,65+wave),p(64,77+wave),blue,1.8)
      for i in 0..<3 {
        let t = (phase*6+Double(i)/3).truncatingRemainder(dividingBy:1)
        oval(90+8*t,69+wave+6*t*t,2.2,2.8,blue)
      }
    case .painting:
      stroke([p(104,45),p(92,99)],wood,4); stroke([p(117,51),p(130,99)],wood,4)
      fill([p(92,43),p(125,40),p(128,72),p(94,75)],ivory)
      oval(117,48,6,6,gold)
      curve(p(96,64),p(101,52),p(110,62),mint,3)
      curve(p(101,66),p(115,53),p(124,58),blue,3)
      stroke([p(65,80+wave),p(95+wave*4,62+wave*2)],wood,2.7)
      oval(96+wave*4,61+wave*2,3.8,3.2,blue)
      oval(84,84,17,9,lightWood,border:true)
      for (offset, color) in [(-5.0,rose),(0,gold),(5,blue)] { oval(84+offset,83,3,3,color) }
    case .pottery:
      table()
      box(91,68,38,10,3,blue); oval(110,67,41,7,mint,border:true)
      let height = 11 + 13*progress
      let vase = Path { path in
        path.move(to:p(103,66)); path.addQuadCurve(to:p(101,66-height),control:p(96+wave,59))
        path.addLine(to:p(116,66-height)); path.addQuadCurve(to:p(116,66),control:p(122-wave,59)); path.closeSubpath()
      }
      g.fill(vase,with:.color(clay)); g.stroke(vase,with:.color(ink),lineWidth:1.1)
      oval(108.5,66-height,15,4,wood,border:true)
      curve(p(101,60),p(108,63+wave),p(117,60),lightWood,1.2)
      // A quiet potter's rib meets the soft clay at the edge of the spinning wheel.
      stroke([p(65,80+wave),p(98,64-wave*2)],wood,2.4)
      oval(98,64-wave*2,5,4,lightWood,border:true)
    case .music:
      table()
      fill([p(63,76),p(121,63),p(133,75),p(70,88)],ink)
      for i in 0..<9 {
        let x=65+Double(i)*6.7, y=77-Double(i)*1.48
        fill([p(x,y),p(x+5.7,y-0.85),p(x+11,y+8.2),p(x+5.3,y+9)],i==Int(phase*18)%2 ? mint : ivory)
        if [0,1,3,4,5,7].contains(i) { stroke([p(x+5,y),p(x+7.5,y+4.1)],ink,2.5) }
      }
      g.draw(Text(verbatim:"♪").font(.system(size:14,weight:.bold)).foregroundStyle(blue),
             at:p(111+wave*3,47-abs(wave)*4))
    case .origami:
      table()
      fill([p(126,62),p(142,66),p(131,74),p(115,69)],gold)
      let fold=wave*3
      fill([p(71,74),p(96,60-fold),p(109,73),p(87,77)],mint)
      fill([p(96,60-fold),p(89,48+fold),p(103,65)],blue)
      fill([p(98,66),p(112,53-fold),p(108,68)],ivory)
      stroke([p(88,75),p(98,66)],blue,1.2)
    }
    // The near paw covers the grip; its pivot stays within the original foreleg's reach.
    let grip = p(65 + wave, 80 + wave)
    oval(grip.x,grip.y,7,5,ivory,border:true)
    if progress >= 0.92, !item.isEmpty {
      symbol(item,138,43,14)
    }
  }
}
