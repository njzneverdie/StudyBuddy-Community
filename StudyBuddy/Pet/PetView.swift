import SwiftUI

struct PetView: View {
  @ObservedObject var b: Buddy
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  var body: some View {
    TimelineView(.animation(minimumInterval: 1 / b.animationFPS, paused: b.displayPaused)) { time in
      let t = time.date.timeIntervalSinceReferenceDate
      let size = b.c.petSize
      let action = b.displayedAction(at: time.date)
      let style = b.c.appearance
      let rule = b.c.bodyCondition
      let posture = PetPosture(thinness: (b.state.thinness * 100).rounded() / 100,
                               maxTorsoNarrowing: rule.maxTorsoNarrowing,
                               maxSlouch: rule.maxSlouch, maxEarDrop: rule.maxEarDrop)
      let holiday = b.c.companion.holiday(on: time.date)
      ZStack {
        Color.clear
        if action != "lounge", holiday?.effect == "snow" { CornerSnow(settings: b.c.snow, time: t) }
        let gardenX = b.c.width * b.c.companion.gardenX
        let phase = min(max(0, b.state.gardenVisits ?? 0), b.c.companion.plants.count - 1)
        VStack(spacing: -size * 0.08) {
          Text(phase == b.c.companion.plants.count - 1 ? b.c.journal.crop.symbol : b.c.companion.plants[phase]).font(.system(size: size * 0.34))
          RoundedRectangle(cornerRadius: size * 0.04).fill(.brown.gradient)
            .frame(width: size * 0.26, height: size * 0.14)
        }.position(x: gardenX, y: b.c.height - b.cropRect.midY)
        if let holiday {
          Text(holiday.symbol).font(.system(size: size * 0.57)).position(
            x: size * 0.32, y: b.c.height - size * 0.34)
        }
        if let since = b.wateringSince {
          let flow = time.date.timeIntervalSince(since).truncatingRemainder(dividingBy: 1)
          Text("💧").font(.system(size: size * 0.19)).position(
            x: b.x + (gardenX - b.x) * flow, y: b.c.height - size * 0.58 + size * 0.33 * flow)
        }
        if let meal = b.visibleMeal(time.date) {
          BuffetView(dishes: meal.dishes, time: t, name: meal.name)
            .frame(width: b.tableRect.width, height: b.tableRect.height)
            .position(x: b.tableRect.midX, y: b.c.height - b.tableRect.midY)
        } else if action != "workout" && action != "lounge" && action != "hobby" && action != "oilPainting" && b.wash == nil {
          Group {
            if let bench = b.sprites.item("bench") {
              Image(nsImage: bench).resizable().scaledToFit()
            } else {
              VStack(spacing: 0) {
                Capsule().fill(.indigo.gradient).frame(
                  width: size * b.c.appearance.benchWidth, height: size * style.benchTopHeight)
                HStack {
                  Rectangle()
                  Spacer()
                  Rectangle()
                }.foregroundStyle(.secondary).frame(
                  width: size * style.benchLegWidth, height: size * style.benchLegHeight)
              }
            }
          }.frame(width: size, height: size * style.benchLegWidth)
            .position(x: b.c.width * b.c.benchX, y: b.c.height - size * style.benchYOffset)
        }
        if action == "eat", b.mealDish != nil, let symbol = b.servedSymbol, let start = b.servedFromX {
          let flight = max(0, 1 - time.date.timeIntervalSince(b.ateAt) / b.c.eventDuration)
          Text(symbol).font(.system(size: size * 0.25))
            .position(
              x: b.x + (start - b.x) * flight,
              y: b.c.height - size * 0.45 - sin(flight * .pi) * size * 0.58
            ).zIndex(1)
        }
        if action == "eat", let food = b.foodSize {
          let remaining = max(0, 1 - time.date.timeIntervalSince(b.ateAt) / b.c.eventDuration)
          Group {
            if let img = b.sprites.item("food_" + food) {
              Image(nsImage: img).resizable().scaledToFit()
            } else {
              Text(b.c.foodSymbols[food] ?? "•")
            }
          }.frame(width: size * style.foodWidth, height: size * style.foodWidth).zIndex(1)
            .position(
              x: b.x + (b.c.width / 2 - b.x) * remaining,
              y: b.c.height - size / 2 - (b.c.height - size) * remaining)
        }
        if action == "hobby", let hobby = b.hobby {
          let width = min(b.c.width, size * 1.85)
          let dog = b.sprites.sprite(stage: b.state.stage(b.c), action: "idle", index: 1)
            ?? b.sprites.builtIn.image(action: "idle", physique: b.state.physique(b.c))
          HobbySceneView(action: hobby.action, item: hobby.item, progress: hobby.progress(at: time.date)) {
            ZStack {
              if let dog {
                Image(nsImage: b.sprites.conditioned(dog, posture: posture)).resizable().scaledToFit()
              } else {
                character("idle", t, posture: posture)
              }
              if let outfit = b.outfit(on: time.date) {
                WeekdayClothes(pin: b.c.weeklyLife.pin(on: time.date), outfit: outfit, action: "idle",
                               physique: b.state.physique(b.c), posture: posture)
              }
            }
          }
          .frame(width: width, height: width * 108 / 160)
          .position(x: min(b.c.width - width / 2, max(width / 2, b.x)), y: b.c.height - width * 54 / 160)
        } else if action == "lounge", let juice = b.loungeJuice {
          let width = min(b.c.width, size * 2.24)
          let dog = b.sprites.sprite(stage: b.state.stage(b.c), action: "idle", index: 1)
            ?? b.sprites.builtIn.image(action: "idle", physique: b.state.physique(b.c))
          LoungeView(juice: juice, sprite: dog.map { b.sprites.conditioned($0, posture: posture) }, phase: t / b.c.weeklyLife.sipSeconds,
                     outfit: b.outfit(on: time.date), pin: b.c.weeklyLife.pin(on: time.date), physique: b.state.physique(b.c), posture: posture)
            .frame(width: width, height: width * 0.60)
            .position(x: b.x, y: b.c.height - width * 0.30)
        } else if action == "workout", let index = b.exerciseIndex {
          let width = min(b.c.width, size * 1.85)
          Group {
            let frame = 1 + Int(t / b.c.frameSeconds) % (b.c.frames["workout"] ?? 1)
            if b.activeSet, b.state.gymLook == nil,
              let custom = b.sprites.sprite(
                stage: b.state.stage(b.c), action: "workout", index: frame)
            {
              Image(nsImage: b.sprites.conditioned(custom, posture: posture)).resizable().scaledToFit()
            } else {
              ExerciseView(
                move: b.c.dailyLife.exercises[index].move,
                phase: b.exerciseElapsed / b.c.companion.repSeconds, physique: b.state.physique(b.c),
                kit: b.gymKit(for: b.activeSet ? (b.state.completedSets ?? 0) : index), posture: posture
              )
            }
          }
          .frame(width: width, height: width * 112 / 154)
          .position(
            x: min(b.c.width - width / 2, max(width / 2, b.x)), y: b.c.height - width * 56 / 154)
        } else {
          let index = Int(t / b.c.frameSeconds) % (b.c.frames[action] ?? 1) + 1
          Group {
            if let sprite = b.sprites.sprite(
              stage: b.state.stage(b.c), action: action == "oilPainting" ? "idle" : action, index: index)
            {
              Image(nsImage: b.sprites.conditioned(sprite, posture: posture)).resizable().scaledToFit()
            } else {
              let repTime =
                max(0, b.focus.elapsed(b.uptime) - b.c.companion.focusSeconds)
                / b.c.companion.repSeconds
              let lowered = (1 + cos(repTime * 2 * Double.pi)) / 2
              if let img = b.sprites.builtIn.image(
                action: action == "oilPainting" ? "idle" : action, physique: b.state.physique(b.c), lowered: lowered)
              {
                Image(nsImage: b.sprites.conditioned(img, posture: posture)).resizable().scaledToFit().frame(width: size, height: size)
              } else {
                character(action == "oilPainting" ? "idle" : action, t, posture: posture)
              }
            }
          }
            .frame(width: size, height: size)
            .overlay {
              if b.wash == nil, let outfit = b.outfit(on: time.date) {
                WeekdayClothes(pin: b.c.weeklyLife.pin(on: time.date), outfit: outfit, action: action, physique: b.state.physique(b.c), posture: posture)
              }
              if let wash = b.wash {
                WashProps(action: wash.action, phase: t / b.c.dailyLife.hygiene.motionSeconds)
                  .offset(y: size * posture.headDrop(at: 0.45))
              }
            }
            .rotationEffect(.degrees(sin(t / b.c.frameSeconds) * (action == "walk" ? 3 : action == "angry" ? 4 : 0)), anchor: .bottom)
            .scaleEffect(x: action == "oilPainting" ? (b.x < b.c.width / 2 ? 1 : -1) : b.direction,
                         y: 1 + sin(t / b.c.frameSeconds) * (action == "eat" ? 0.027 : 0.009), anchor: .bottom)
            .offset(y: action == "walk" ? -abs(sin(t / b.c.frameSeconds)) * size * 0.035 : 0)
            .rotationEffect(.degrees(b.cursorPlay.phase == .rolling ? (reduceMotion ? 35 : 85) : b.cursorPlay.phase == .watching ? 9 : 0))
            .offset(y: !reduceMotion && b.cursorPlay.phase == .chasing ? -abs(sin(t * 8)) * size * 0.07 : 0)
            .position(x: b.x, y: b.c.height - size / 2)
        }
        if action == "oilPainting", let work = b.taskCompanion.session?.painting {
          AtelierScene(work:work, center:b.x, size:size, width:b.c.width, height:b.c.height,
                       elapsed:b.taskCompanion.earned(at:b.uptime), brushSeconds:b.c.atelier.brushSeconds)
        }
        if let gift = b.latestGift, let finish = gift.finishedAt, time.date >= finish,
           time.date.timeIntervalSince(finish) < b.c.atelier.giftSeconds {
          VStack(spacing:2) {
            OilCanvas(work:gift).frame(width:size*0.64).padding(2).background(Color(petHex:"D8BA93"))
            Text("送給你！").font(.caption2.bold()).padding(.horizontal,4).background(.regularMaterial,in:Capsule())
          }.position(x:min(b.c.width-size/2,max(size/2,b.x)),y:b.c.height-size*1.4)
            .allowsHitTesting(false)
        }
        TomorrowNoteProp(buddy:b)
        if b.cursorPlay.phase == .chasing || b.cursorPlay.phase == .watching {
          Image(systemName:"sparkle").font(.system(size:size*0.17)).foregroundStyle(.yellow)
            .shadow(color:.orange,radius:3).position(x:b.cursorPlay.light.x,y:b.c.height-b.cursorPlay.light.y)
            .allowsHitTesting(false)
        } else if b.cursorPlay.phase == .rolling {
          Image(systemName:"heart.fill").foregroundStyle(.pink).position(x:b.x,y:b.c.height-size)
        }
        if let studying = b.visitorStudying, let guest = b.visitorRect {
          VStack(spacing: 0) {
            Text(studying ? "朋友・專注中" : "朋友來訪").font(.caption2)
              .padding(.horizontal, 4).background(.regularMaterial, in: Capsule())
            if let friend = b.sprites.visitorPortrait {
              Image(nsImage: friend).resizable().scaledToFit()
            } else { Text("🐕") }
          }.frame(width: guest.width, height: guest.height)
            .position(x: guest.midX, y: b.c.height - guest.midY)
        }
        BedtimeBlanketOverlay(b:b,date:time.date)
        if time.date < b.heartUntil {
          Image(systemName: "heart.fill").foregroundStyle(.pink).offset(
            y: -size * 0.12
              * (1 - b.heartUntil.timeIntervalSince(time.date) / b.c.companion.heartSeconds)
          )
          .position(x: b.x, y: b.c.height - size)
        } else if action == "workout", let index = b.exerciseIndex {
          let total = b.activeSet ? b.c.companion.reps : b.c.dailyLife.previewReps
          let rep = min(total, 1 + Int(b.exerciseElapsed / b.c.companion.repSeconds))
          Text("\(b.c.dailyLife.exercises[index].name)  \(rep)/\(total)").font(
            .caption.bold().monospacedDigit()
          ).padding(4)
            .background(.regularMaterial, in: Capsule())
            .position(x: min(b.c.width - size, max(size, b.x)), y: b.c.height - size * 1.43)
        } else if let wash = b.wash {
          Text(b.c.dailyLife.hygiene.step(wash.action).label).font(.caption.bold())
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(.regularMaterial, in: Capsule())
            .position(x: b.x, y: b.c.height - size * 1.12)
        } else if action != "lounge" && !b.bubble.isEmpty {
          SpeechBubbleView(text: b.bubble, style: style).position(
            x: b.c.width / 2, y: b.c.height - size - b.c.margin * style.bubbleGap)
        }
      }
    }.frame(width: b.c.width, height: b.c.height)
  }
  func character(_ action: String, _ t: Double, posture: PetPosture = .healthy) -> some View {
    let size = b.c.petSize
    let beat = sin(t / b.c.frameSeconds)
    let walk = action == "walk"
    let lift = action == "workout"
    let pose = action == "idle" ? b.c.neutralPoses[b.state.label(b.c)] : nil
    let style = b.c.appearance
    let facePose = action == "idle" && posture.thinness >= b.c.bodyCondition.moderateThreshold ? "tired" : pose
    let face = b.c.faces[action] ?? b.c.faces[facePose ?? "calm"] ?? "•ᴗ•"
    let width = size * (style.torsoWidth + style.growth * b.state.physique(b.c)) * posture.widthScale(at: 0.8)
    return ZStack {
      HStack(spacing: size * style.footSpacing * posture.widthScale(at: 0.9)) {
        ForEach([1.0, -1.0], id: \.self) { side in
          Capsule().fill(.indigo).frame(
            width: size * style.feetWidth, height: size * style.footHeight
          ).offset(y: walk ? beat * side * size * style.stepHeight : 0)
        }
      }.offset(y: size * style.footOffset)
      RoundedRectangle(cornerRadius: size * style.torsoRadius).fill(.teal.gradient).frame(
        width: width, height: size * style.torsoHeight
      ).offset(y: size * style.torsoOffset)
      FallbackEars(posture: posture, coat: Color(red: 1, green: style.skinGreen, blue: style.skinBlue))
        .frame(width: size * style.headWidth, height: size * style.headWidth)
        .offset(y: size * (posture.headDrop(at: 0.36) - style.headOffset - style.headWidth * 0.15))
      Circle().fill(Color(red: 1, green: style.skinGreen, blue: style.skinBlue).gradient).frame(
        width: size * style.headWidth
      ).overlay(
        Capsule().fill(.teal).frame(width: size * style.headWidth, height: size * style.bandHeight)
          .offset(y: -size * style.bandOffset)
      ).overlay(
        Text(face).font(.system(size: size * style.faceSize, weight: .bold)).foregroundStyle(.black)
      ).offset(y: size * (posture.headDrop(at: 0.36) - style.headOffset))
      HStack(spacing: width * style.armSpacing) {
        ForEach([0, 1], id: \.self) { _ in
          Capsule().fill(.orange).frame(
            width: size * style.armWidth, height: size * style.armHeight)
        }
      }.offset(
        y: lift
          ? beat * size * style.liftHeight
          : (action == "levelup" || pose == "proud" || pose == "stretch"
            ? -size * style.liftHeight : size * style.armOffset))
        .offset(y: action == "idle" && (pose == "proud" || pose == "stretch")
                ? size * (style.armOffset + style.liftHeight) * posture.thinness : 0)
      if lift {
        Image(systemName: "dumbbell.fill").foregroundStyle(.indigo).offset(
          y: (beat - 1) * size * style.liftHeight)
      }
    }.rotationEffect(
      .degrees(
        action == "sick"
          ? style.sickTilt
          : action == "sleep"
            ? style.sleepTilt
            : pose == "stretch"
              ? beat * style.stretchTilt : pose == "down" ? style.sleepTilt / 2 : 0)
    )
    .offset(
      y: abs(beat) * (walk || action == "angry" ? -size * style.bounce : -size * style.breath))
  }
}

/// Two short, broad ears preserve the Chihuahua silhouette without any image assets.
private struct FallbackEars: View {
  let posture: PetPosture
  let coat: Color

  var body: some View {
    Canvas { context, size in
      for side in [-1.0, 1.0] {
        func point(_ x: Double, _ y: Double) -> CGPoint {
          CGPoint(x: size.width * (0.5 + x * side), y: size.height * (y + 0.15))
        }
        let tip = -0.10 + posture.earDrop * 1.7
        var ear = Path()
        ear.move(to: point(0.10, 0.16))
        ear.addQuadCurve(to: point(0.49, tip), control: point(0.33, tip - 0.05))
        ear.addQuadCurve(to: point(0.35, 0.38), control: point(0.50, 0.21))
        ear.closeSubpath()
        context.fill(ear, with: .color(coat))
        var inner = Path()
        inner.move(to: point(0.21, 0.17))
        inner.addQuadCurve(to: point(0.44, tip + 0.075), control: point(0.35, tip + 0.035))
        inner.addLine(to: point(0.35, 0.25))
        inner.closeSubpath()
        context.fill(inner, with: .color(.pink.opacity(0.45)))
      }
    }
  }
}
