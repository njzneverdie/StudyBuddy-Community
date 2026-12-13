import SwiftUI

struct AtelierScene: View {
  let work: SessionPainting
  let center, size, width, height, elapsed, brushSeconds: Double
  @Environment(\.accessibilityReduceMotion) private var reduce
  var body: some View {
    let right = center < width / 2
    let side = right ? 1.0 : -1.0
    let easel = min(width - size * 0.38, max(size * 0.38, center + side * size * 0.72))
    let mark = reduce ? 0 : sin(elapsed * 2 * .pi / brushSeconds)
    let detail = elapsed < brushSeconds ? 0.15 : (elapsed < brushSeconds * 2 ? 0.5 : 1.0)
    ZStack {
      Canvas { ctx, _ in
        func line(_ a: CGPoint, _ b: CGPoint, _ shade: Color, _ thickness: Double) {
          var path = Path(); path.move(to:a); path.addLine(to:b)
          ctx.stroke(path, with:.color(shade), style:StrokeStyle(lineWidth:thickness, lineCap:.round))
        }
        for sign in [-1.0, 1.0] {
          line(CGPoint(x:easel+size*0.09*sign,y:height-size*0.69),
               CGPoint(x:easel+size*0.27*sign,y:height-size*0.03),.brown,size*0.045)
        }
      }
      OilCanvas(work: work, progress: detail).equatable()
        .frame(width:size*0.62)
        .padding(size*0.025).background(Color(petHex:"B68C63"))
        .rotationEffect(.degrees(-3*side)).position(x:easel,y:height-size*0.46)
      Canvas { ctx, _ in
        let tip = CGPoint(x:easel-side*size*(0.19+0.035*mark),y:height-size*(0.45+0.05*mark))
        var brush = Path(); brush.move(to:CGPoint(x:center+side*size*0.18,y:height-size*0.32)); brush.addLine(to:tip)
        ctx.stroke(brush,with:.color(Color(petHex:"965F42")),style:StrokeStyle(lineWidth:size*0.036,lineCap:.round))
        ctx.fill(Path(ellipseIn:CGRect(x:tip.x-2,y:tip.y-2,width:4,height:4)),with:.color(.teal))
      }
    }.allowsHitTesting(false).accessibilityLabel("吉娃娃正在畫油畫")
  }
}

struct PaintingAlbumView: View {
  @ObservedObject var buddy: Buddy
  @State private var selected: UUID?
  @State private var signing: SessionPainting?
  @State private var exportError: String?
  var body: some View {
    let album = buddy.state.paintingAlbum ?? []
    VStack(alignment:.leading, spacing:12) {
      if let work = album.first(where: { $0.id == selected }) ?? album.last {
        OilCanvas(work: work).padding(8).background(Color(petHex:"D8BA93"))
          .shadow(radius:2).frame(maxWidth:.infinity,maxHeight:.infinity)
        HStack {
          Text(work.title).font(.headline)
          Spacer()
          if let date = work.finishedAt { Text(date, style:.date).foregroundStyle(.secondary) }
        }
        HStack {
          Button { signing = work } label: {
            Label("爪印落款", systemImage: "pawprint.fill")
          }
          Spacer()
          Button("存成 PNG…") { save(work) }
        }
        if let exportError { Text(exportError).font(.caption) }
        if album.count > 1 {
          ScrollView(.horizontal) {
            LazyHStack {
              ForEach(album.reversed()) { item in
                Button { selected = item.id } label: {
                  OilCanvas(work:item).frame(width:62)
                    .overlay { if item.id == work.id { Rectangle().strokeBorder(Color.accentColor,lineWidth:2) } }
                }.buttonStyle(.plain).help(item.title)
              }
            }.padding(2)
          }.frame(height:58)
        }
      } else {
        Text("畫冊裡還沒有作品").font(.title3.bold())
        Text("打開待辦，按「開始陪讀畫畫」。結束陪讀後，第一幅油畫就會放在這裡。")
      }
    }.padding(18).frame(minWidth:340,idealWidth:400,minHeight:250,idealHeight:400)
      .sheet(item: $signing) { work in
        PawSigningStudio(buddy: buddy, paintingID: work.id)
          .id(work.id)
      }
  }
  @MainActor private func save(_ work: SessionPainting) {
    exportError = nil
    let picker = NSSavePanel()
    picker.allowedContentTypes = [.png]
    picker.nameFieldStringValue = work.title + ".png"
    guard picker.runModal() == .OK, let url = picker.url else { return }
    do {
      try OilCanvas(work:work).png(width:buddy.c.recap.postcardPixels).write(to:url, options:.atomic)
    } catch {
      exportError = "無法儲存油畫。" + error.localizedDescription
    }
  }
}

struct PaintingGiftView: View {
  @ObservedObject var buddy: Buddy
  var body: some View {
    if let work = buddy.latestGift {
      HStack {
        OilCanvas(work:work).frame(width:66).padding(2).background(Color(petHex:"D8BA93"))
        VStack(alignment:.leading) {
          Text("「畫好了，送給你！」").font(.headline)
          Text(work.title).font(.caption)
        }
        Spacer()
        Button("收下") { buddy.takePainting(work.id) }
      }.accessibilityElement(children:.contain)
    }
  }
}

/// Each pass must cross a meaningful horizontal distance in the opposite direction.
struct PawWipeStrokes {
  private(set) var passes = 0
  private var pivot: CGFloat?
  private var lastDirection: FloatingPointSign?

  mutating func sample(x: CGFloat, travel: CGFloat) {
    guard (0...1).contains(x), travel.isFinite, travel > 0 else { leaveSurface(); return }
    guard let pivot else { self.pivot = x; return }
    let distance = x - pivot
    if distance.sign == lastDirection {
      // Follow the end of the last stroke until the player actually turns around.
      self.pivot = x
    } else if abs(distance) >= travel {
      passes += 1
      lastDirection = distance.sign
      self.pivot = x
    }
  }

  mutating func leaveSurface() { pivot = nil }

  mutating func useCloth() {
    passes += 1
    pivot = nil
    lastDirection = nil
  }
}

private struct PawSigningStudio: View {
  @ObservedObject var buddy: Buddy
  let paintingID: UUID
  @Environment(\.dismiss) private var dismiss
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var phase = Phase.ink
  @State private var colorID: String?
  @State private var pressStart: Date?
  @State private var inkOpacity = 1.0
  @State private var strokes = PawWipeStrokes()
  @State private var message: String?

  private enum Phase { case ink, place, wipe, clean }
  private var settings: PawStudioSettings { buddy.c.atelier.pawStudio }
  private var pigment: PawStudioSettings.Pigment? {
    settings.colors.first { $0.id == colorID } ?? settings.colors.first
  }
  private var remainingInk: Double {
    switch phase {
    case .ink: return 0
    case .place: return inkOpacity
    case .wipe: return inkOpacity * (1 - Double(strokes.passes) / Double(settings.wipePasses))
    case .clean: return 0
    }
  }
  private var cue: String {
    switch phase {
    case .ink: return "選個顏色，按住肉球沾顏料。按得越久，爪印越濃。"
    case .place: return "點油畫上的任何位置，讓牠踩下爪印。"
    case .wipe: return strokes.passes == 0 ? "「這是我的簽名！」在肉球上左右來回，替牠擦掉顏料。" : "「好癢！」牠偷笑著縮了縮腳。再幫牠擦一擦。"
    case .clean: return "小腳乾淨了。牠把小方巾蓋在鼻尖上，假裝睡著了。"
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Label("爪印落款", systemImage: "pawprint.fill").font(.title3.bold())
        Spacer()
        Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
      }
      if let work = buddy.state.paintingAlbum?.first(where: { $0.id == paintingID }) {
        Text(work.title).font(.headline).foregroundStyle(.secondary)
        OilCanvas(work: work)
          .overlay {
            if phase == .place {
              GeometryReader { geo in
                Color.clear.contentShape(Rectangle())
                  .onTapGesture(coordinateSpace: .local) { point in
                    guard geo.size.width > 0, geo.size.height > 0 else { return }
                    stamp(at: CGPoint(x: point.x / geo.size.width, y: point.y / geo.size.height))
                  }
              }
            }
          }
          .padding(5).background(Color(petHex: "D8BA93"))
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        if phase == .ink || phase == .place {
          HStack {
            ForEach(settings.colors, id: \.id) { color in
              Button {
                colorID = color.id
                pressStart = nil
                phase = .ink
              } label: {
                HStack(spacing: 4) {
                  Circle().fill(Color(petHex: color.hex)).frame(width: 13, height: 13)
                    .overlay { if color.id == pigment?.id { Image(systemName: "checkmark").font(.system(size: 8, weight: .heavy)).foregroundStyle(.white).shadow(radius: 1) } }
                  Text(color.name)
                }
              }.accessibilityAddTraits(color.id == pigment?.id ? [.isSelected] : [])
            }
          }
        }
        HStack(spacing: 14) {
          dogPortrait.frame(width: 70, height: 70).accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 6) {
            Text(message ?? cue).fixedSize(horizontal: false, vertical: true)
            if phase == .place {
              Button("蓋在右下角") { stamp(at: CGPoint(x: 1, y: 1)) }
            } else if phase == .clean || phase == .wipe {
              HStack {
                if phase == .wipe {
                  Button("擦一下") { advanceWipe() }
                }
                Button("重新落款") { resetInk() }
              }
            }
          }
          Spacer(minLength: 0)
          if (phase == .ink || phase == .wipe), let pigment {
            pawPad(pigment)
          }
        }
      } else {
        Text("畫冊裡找不到這幅作品。")
      }
    }
    .padding(20)
    .frame(width: 460, height: 470)
  }

  @ViewBuilder private func pawPad(_ color: PawStudioSettings.Pigment) -> some View {
    let shade = Color(petHex: color.hex)
    GeometryReader { geo in
      let bounds = CGRect(origin: .zero, size: geo.size)
      if phase == .ink {
        TimelineView(.animation(paused: pressStart == nil || reduceMotion)) { tick in
          let opacity = pressStart.map { settings.opacity(forHold: tick.date.timeIntervalSince($0)) } ?? 0
          paw(shade: shade, opacity: opacity, tucked: false)
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
          .onChanged { event in if pressStart == nil { pressStart = event.time } }
          .onEnded { event in
            defer { pressStart = nil }
            guard bounds.contains(event.location), let start = pressStart else { return }
            loadInk(for: event.time.timeIntervalSince(start))
          })
        .focusable()
        .onKeyPress(keys: [.space, .return]) { _ in loadInk(for: settings.soakSeconds); return .handled }
        .accessibilityRepresentation { Button("沾滿顏料") { loadInk(for: settings.soakSeconds) } }
        .help("按住肉球沾色，或按空白鍵沾滿")
      } else {
        paw(shade: shade, opacity: remainingInk, tucked: !strokes.passes.isMultiple(of: 2))
          .contentShape(Rectangle())
          .onContinuousHover { hover in
            switch hover {
            case .active(let point): wipe(point, in: bounds)
            case .ended: strokes.leaveSurface()
            }
          }
          .simultaneousGesture(DragGesture(minimumDistance: 0)
            .onChanged { wipe($0.location, in: bounds) }
            .onEnded { _ in strokes.leaveSurface() })
          .accessibilityHidden(true)
      }
    }
    .frame(width: 70, height: 62)
  }

  private func paw(shade: Color, opacity: Double, tucked: Bool) -> some View {
    ZStack {
      RoundedRectangle(cornerRadius: 14).fill(.quaternary)
      Image(systemName: "pawprint.fill").resizable().scaledToFit()
        .foregroundStyle(Color(petHex: "DEB8A5"))
        .overlay { Image(systemName: "pawprint.fill").resizable().scaledToFit().foregroundStyle(shade.opacity(opacity)) }
        .padding(9)
        .scaleEffect(tucked && !reduceMotion ? 0.84 : 1)
        .animation(reduceMotion ? nil : .default, value: tucked)
    }
  }

  private var dogPortrait: some View {
    let action = phase == .clean ? "sleep" : phase == .wipe ? "levelup" : "idle"
    let image = buddy.sprites.sprite(stage: buddy.state.stage(buddy.c), action: action, index: 1)
      ?? buddy.sprites.builtIn.image(action: action, physique: buddy.state.physique(buddy.c))
    return GeometryReader { geo in
      ZStack {
        if let image { Image(nsImage: image).resizable().scaledToFit() }
        else { Text("🐶").font(.system(size: geo.size.height * 0.75)) }
        if phase == .clean {
          Canvas { context, size in
            let cloth = Path { path in
              path.move(to: CGPoint(x: size.width * 0.42, y: size.height * 0.64))
              path.addQuadCurve(to: CGPoint(x: size.width * 0.74, y: size.height * 0.69),
                                control: CGPoint(x: size.width * 0.61, y: size.height * 0.62))
              path.addLine(to: CGPoint(x: size.width * 0.65, y: size.height * 0.82))
              path.closeSubpath()
            }
            context.fill(cloth, with: .color(Color(petHex: "B8C8ED")))
            context.stroke(cloth, with: .color(Color(petHex: "6E729A")), lineWidth: 1)
          }
        }
      }.frame(width: geo.size.width, height: geo.size.height)
    }
  }

  private func resetInk() {
    pressStart = nil
    strokes = PawWipeStrokes()
    message = nil
    phase = .ink
  }

  private func loadInk(for duration: TimeInterval) {
    guard phase == .ink else { return }
    inkOpacity = settings.opacity(forHold: duration)
    phase = .place
  }

  private func stamp(at point: CGPoint) {
    guard phase == .place, let pigment else { return }
    guard buddy.stampPainting(paintingID, at: point, pigment: pigment, opacity: inkOpacity) else {
      message = "爪印沒有存好，可以再試一次。"
      return
    }
    message = nil
    strokes = PawWipeStrokes()
    phase = .wipe
  }

  private func wipe(_ point: CGPoint, in bounds: CGRect) {
    guard phase == .wipe else { return }
    guard bounds.width > 0, bounds.contains(point) else { strokes.leaveSurface(); return }
    strokes.sample(x: point.x / bounds.width, travel: settings.wipeTravelFraction)
    if strokes.passes >= settings.wipePasses { phase = .clean }
  }

  private func advanceWipe() {
    guard phase == .wipe else { return }
    strokes.useCloth()
    if strokes.passes >= settings.wipePasses { phase = .clean }
  }
}
