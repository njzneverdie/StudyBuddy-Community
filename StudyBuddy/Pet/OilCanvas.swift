import SwiftUI

/// All marks use canvas coordinates so the easel and the framed gift share the same original.
struct OilCanvas: View, Equatable {
  let work: SessionPainting
  var progress = 1.0

  var body: some View {
    Canvas { context, size in Self.draw(work, progress: progress, in: context, size: size) }
      .aspectRatio(1.25, contentMode: .fit)
      .accessibilityLabel(work.title)
  }

  @MainActor func png(width: Int) throws -> Data {
    let renderer = ImageRenderer(content: frame(width: Double(width), height: Double(width) * 0.8))
    renderer.scale = 1
    guard let image = renderer.cgImage,
          let data = NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:]) else {
      throw CocoaError(.fileWriteUnknown)
    }
    return data
  }

  static func draw(_ work: SessionPainting, progress: Double, in source: GraphicsContext, size: CGSize) {
    var g = source
    g.scaleBy(x: size.width / 160, y: size.height / 128)
    let bounds = CGRect(x: 0, y: 0, width: 160, height: 128)
    g.clip(to: Path(bounds))
    var seed = UInt64(work.pigmentSeed)
    func random() -> Double {
      seed = seed &* 6364136223846793005 &+ 1442695040888963407
      return Double(seed >> 32) / Double(UInt32.max)
    }
    func paint(_ hex: String) -> Color { Color(petHex: hex) }
    func oval(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ color: Color) {
      g.fill(Path(ellipseIn: CGRect(x:x, y:y, width:w, height:h)), with: .color(color))
    }
    func stroke(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ color: Color, _ thickness: Double) {
      var path = Path(); path.move(to:a); path.addQuadCurve(to:c, control:b)
      g.stroke(path, with:.color(color), style:StrokeStyle(lineWidth:thickness, lineCap:.round))
    }
    func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x:x,y:y) }
    func fur(_ rect: CGRect, highlight: Color, shadow: Color) {
      var layer = g
      layer.clip(to: Path(ellipseIn:rect))
      for _ in 0..<58 {
        let u = random(), v = random()
        let x = rect.minX + rect.width*u, y = rect.minY + rect.height*v
        let dx = (1.5+random()*3.5)*(1-2*u)
        let length = 1+random()*2.4
        var bristle = Path()
        bristle.move(to:p(x,y))
        bristle.addQuadCurve(to:p(x+dx,y+length),control:p(x+dx*0.7,y+0.5))
        let pigment = v*0.65+u*0.35 > 0.53 ? shadow : highlight
        layer.stroke(bristle,with:.color(pigment.opacity(0.28)),style:StrokeStyle(lineWidth:0.6+random()*0.65,lineCap:.round))
      }
    }
    let night = work.kind == .cat, pond = work.kind == .duck
    let sky = paint(night ? "435272" : pond ? "BBDBCE" : "EEC8AF")
    let grass = paint(night ? "546D74" : pond ? "79A99D" : "8DA788")
    let paper = paint("F6E9CB"), ink = paint("483D41"), blush = paint("DE9A86")
    let ochre = paint("E6B35C")
    g.fill(Path(bounds), with:.color(paper))
    // The same seed reproduces each mark in the album and at every zoom level.
    g.fill(Path(bounds), with:.linearGradient(Gradient(colors:[sky,paper]), startPoint:p(45,0), endPoint:p(95,102)))
    for _ in 0..<75 {
      let x = random()*165, y = random()*89, d = random()*16+3
      stroke(p(x,y),p(x+d/2,y-2),p(x+d,y-1),paper.opacity(random()*0.21),random()*2+0.6)
    }
    let sunX = 12 + random()*35
    oval(sunX,13,18,18,paper)
    if night { oval(sunX+6,10,17,17,sky) }
    let horizon = Path { path in
      path.move(to:p(0,85)); path.addQuadCurve(to:p(88,78),control:p(48,58))
      path.addQuadCurve(to:p(160,69),control:p(134,90)); path.addLine(to:p(160,128))
      path.addLine(to:p(0,128)); path.closeSubpath()
    }
    g.fill(horizon, with:.color(grass))
    var meadow = g
    meadow.clip(to:horizon)
    for _ in 0..<110 {
      let x = random()*165, y = 69+random()*59, length = 2+random()*11
      var dab = Path(); dab.move(to:p(x,y))
      dab.addQuadCurve(to:p(x+length,y-1.5),control:p(x+length*0.6,y-2.4))
      let color = random() > 0.52 ? paper : paint(pond ? "487E78" : "526E59")
      meadow.stroke(dab,with:.color(color.opacity(0.2)),style:StrokeStyle(lineWidth:1+random()*1.6,lineCap:.round))
    }
    if progress > 0.28 {
      let center = 82.0 + (random()-0.5)*19
      switch work.kind {
      case .rabbit:
        oval(center-17,72,37,28,paper); oval(center-25,81,12,12,.white)
        oval(center-1,50,30,30,paper)
        oval(center+1,27,9,32,paper); oval(center+15,24,9,34,paper)
        oval(center+4,32,3,19,blush); oval(center+18,29,3,20,blush)
        fur(CGRect(x:center-17,y:72,width:37,height:28),highlight:.white,shadow:paint("BDAF94"))
        fur(CGRect(x:center-1,y:50,width:30,height:30),highlight:.white,shadow:paint("BDAF94"))
        oval(center+7,94,12,5,paper); stroke(p(center+11,98),p(center+14,96),p(center+18,97),paint("D7C4A6"),0.9)
        oval(center+18,60,3,4,ink); oval(center+25,66,4,3,blush)
        oval(center+12,68,7,3,blush.opacity(0.7))
      case .cat:
        oval(center-27,73,51,25,ochre)
        let head = Path { path in
          path.move(to:p(center,72)); path.addLine(to:p(center+1,54)); path.addLine(to:p(center+10,61))
          path.addQuadCurve(to:p(center+19,61),control:p(center+14,60))
          path.addLine(to:p(center+29,53)); path.addLine(to:p(center+29,73))
          path.addQuadCurve(to:p(center,72),control:p(center+17,97)); path.closeSubpath()
        }
        g.fill(head,with:.color(ochre))
        fur(CGRect(x:center-27,y:73,width:51,height:25),highlight:paper,shadow:paint("A56948"))
        for stripe in [0.0,5,10] {
          stroke(p(center+7+stripe,62),p(center+8+stripe,65),p(center+9+stripe,67),paint("B18358"),1.5)
        }
        stroke(p(center+5,72),p(center+8,76),p(center+11,72),ink,1.4)
        stroke(p(center+18,72),p(center+21,76),p(center+24,72),ink,1.4)
        stroke(p(center-21,82),p(center-43,102),p(center-2,95),paint("B47950"),6)
      case .duck:
        oval(center-34,87,70,13,paint("567E61"))
        oval(center-21,69,44,21,ochre); oval(center+2,50,24,26,ochre)
        oval(center+19,62,15,5,paint("C78355")); oval(center+16,57,3,4,ink)
        fur(CGRect(x:center-21,y:69,width:44,height:21),highlight:paper,shadow:paint("BA934D"))
        stroke(p(center-12,76),p(center-5,88),p(center+6,76),paper,2)
      }
    }
    if progress > 0.62 {
      for _ in 0..<46 {
        let x = random()*160, y = 90+random()*39, len = 3+random()*6
        if pond {
          stroke(p(x,y),p(x+len,y+2),p(x+len*2,y),paper.opacity(0.47),1.4)
        } else {
          stroke(p(x,y),p(x+1,y-3),p(x+3,y-len),grass.opacity(0.9),2)
          oval(x+1,y-len-1,3+random()*3,2+random()*2,night ? paper : blush)
        }
      }
    }
    for _ in 0..<210 {
      let x = random()*160, y = random()*128
      stroke(p(x,y),p(x+1,y-0.5),p(x+2+random()*3,y-1),paper.opacity(0.23),0.65)
    }
    if let mark = work.pawPrint {
      drawPaw(mark, in: g, bounds: bounds)
    }
  }

  private static func drawPaw(_ mark: PaintingPawPrint, in canvas: GraphicsContext, bounds: CGRect) {
    guard (0...1).contains(mark.x), (0...1).contains(mark.y), (0...1).contains(mark.opacity),
          mark.widthFraction > 0, mark.widthFraction <= 1, PawStudioSettings.validHex(mark.hex) else { return }
    let width = min(bounds.width * mark.widthFraction, bounds.height)
    let x = min(max(mark.x * bounds.width - width / 2, 0), bounds.width - width)
    let y = min(max(mark.y * bounds.height - width / 2, 0), bounds.height - width)
    var g = canvas
    g.translateBy(x: x, y: y)
    g.scaleBy(x: width, y: width)
    let ink = GraphicsContext.Shading.color(Color(petHex: mark.hex).opacity(mark.opacity))
    let pad = Path { p in
      p.move(to: .init(x: 0.22, y: 0.78))
      p.addQuadCurve(to: .init(x: 0.48, y: 0.46), control: .init(x: 0.37, y: 0.44))
      p.addQuadCurve(to: .init(x: 0.78, y: 0.74), control: .init(x: 0.61, y: 0.42))
      p.addQuadCurve(to: .init(x: 0.66, y: 0.94), control: .init(x: 0.90, y: 0.98))
      p.addQuadCurve(to: .init(x: 0.39, y: 0.94), control: .init(x: 0.49, y: 0.86))
      p.addQuadCurve(to: .init(x: 0.22, y: 0.78), control: .init(x: 0.15, y: 1.00))
      p.closeSubpath()
    }
    g.fill(pad, with: ink)
    for toe in [CGRect(x: 0.05, y: 0.30, width: 0.19, height: 0.28),
                CGRect(x: 0.27, y: 0.06, width: 0.20, height: 0.32),
                CGRect(x: 0.53, y: 0.04, width: 0.20, height: 0.31),
                CGRect(x: 0.77, y: 0.26, width: 0.18, height: 0.28)] {
      g.fill(Path(ellipseIn: toe), with: ink)
    }
  }
}
