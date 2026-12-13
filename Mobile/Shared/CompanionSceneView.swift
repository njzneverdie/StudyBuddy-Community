import SwiftUI

struct CompanionScene {
  typealias Action = CompanionSnapshot.Scene.Action
  let snapshot: CompanionSnapshot?
  let date: Date
  let face: FocusFace
  var isLastObservation = false

  var frame: CompanionSnapshot.Scene.Frame? { snapshot?.values.scene?.frame(at: date) }
  var action: Action? {
    if let action = frame?.action {
      switch action {
      case .idle, .walk, .sleep, .frown, .angry, .study:
        if face != .calm { return face == .angry ? .angry : .frown }
      default: break
      }
      return action
    }
    if face != .calm { return face == .angry ? .angry : .frown }
    return nil
  }

  var label: String { isLastObservation ? "上次看到・" + actionLabel : actionLabel }

  private var actionLabel: String {
    switch action {
    case .hobby:
      switch frame?.hobby {
      case .cooking: return "炒菜"
      case .baking: return "拌麵糊"
      case .flowers: return "種花"
      case .herbs: return "種香草"
      case .fruit: return "照顧果樹"
      case .painting: return frame?.renewable == true ? "畫油畫" : "畫水彩"
      case .pottery: return "拉陶胚"
      case .music: return "彈琴"
      case .origami: return "摺紙"
      case nil: return "做手作"
      }
    case .brush: return "刷牙"
    case .washFace: return "洗臉"
    case .shower: return "洗澡"
    case .workout:
      switch frame?.exercise {
      case "fly": return "啞鈴飛鳥"
      case "bench": return "臥推"
      case "curl": return "二頭彎舉"
      case "press": return "肩推"
      case "lateral": return "側平舉"
      case "row": return "划船"
      case "squat": return "深蹲"
      case "triceps": return "三頭伸展"
      default: return "健身"
      }
    case .study: return "陪你專注"
    case .idle: return "待機"
    case .walk: return "散步"
    case .sleep: return "休息"
    case .frown: return "有點沒精神"
    case .angry: return "生氣了"
    case .eat: return frame?.meal ?? "吃點心"
    case .watering: return "澆花"
    case .lounge: return "曬太陽"
    case .levelup: return "升級慶祝"
    case .sick: return "生病休養"
    case nil: return snapshot == nil ? "尚未連結桌寵" : "等候 Mac 更新"
    }
  }

  var exercisePhase: Double {
    if let frame, let start = frame.setStartedAt, let seconds = frame.repSeconds, seconds > 0 {
      return max(0, date.timeIntervalSince(start) / seconds)
    }
    return date.timeIntervalSinceReferenceDate * 0.5
  }

  var detail: String? {
    guard !isLastObservation else { return nil }
    if let taste = frame?.tasteTitle, let expiry = frame?.tasteUntil, date < expiry {
      return "剛做好" + taste
    }
    if action == .workout, let frame, let rep = frame.repetition(at: date), let total = frame.totalReps {
      return "第 " + String(rep) + " / " + String(total) + " 下"
    }
    if action == .study, let minutes = frame?.studyMinutes { return "今日陪讀 " + String(minutes) + " 分" }
    return nil
  }

  var sprite: String {
    if frame == nil { return action?.rawValue ?? (snapshot?.values.sick == true ? "sick" : "idle") }
    if action != frame?.action { return action?.rawValue ?? "idle" }
    return frame?.sprite ?? "idle"
  }

  static func transitions(after now: Date, snapshot: CompanionSnapshot?, reaction: PhoneReaction?) -> [Date] {
    var dates: Set<Date> = [now]
    if let reaction { dates.formUnion([reaction.softens, reaction.ends]) }
    var remainingRepEntries = 32
    for frame in snapshot?.values.scene?.frames ?? [] {
      dates.formUnion([frame.startsAt, frame.endsAt])
      if let heart = frame.heartUntil, heart < frame.endsAt { dates.insert(heart) }
      if let expiry = frame.tasteUntil, expiry < frame.endsAt { dates.insert(expiry) }
      if frame.action == .workout, let start = frame.setStartedAt, let seconds = frame.repSeconds,
         seconds >= 1, let total = frame.totalReps, (2...32).contains(total) {
        for rep in 1..<total {
          if remainingRepEntries == 0 { break }
          let next = start.addingTimeInterval(seconds * Double(rep))
          if next > now && next >= frame.startsAt && next < frame.endsAt, dates.insert(next).inserted {
            remainingRepEntries -= 1
          }
        }
      }
    }
    return dates.filter { $0 >= now }.sorted()
  }
}

struct CompanionSceneView: View {
  let scene: CompanionScene
  private var physique: Double { Double(scene.snapshot?.values.stage ?? 1) }
  private var posture: PetPosture {
    let shape = PhoneRules.shared.posture
    return PetPosture(thinness: scene.snapshot?.values.thinness ?? 0,
                      maxTorsoNarrowing: shape.maxTorsoNarrowing,
                      maxSlouch: shape.maxSlouch, maxEarDrop: shape.maxEarDrop)
  }
  private var outfit: WeekdayOutfit? {
    guard let frame = scene.frame, let style = frame.outfit.flatMap(ClothingStyle.init(rawValue:)),
          let fabric = frame.fabric, let trim = frame.trim else { return nil }
    return WeekdayOutfit(weekday: 0, name: "", style: style, fabric: fabric, trim: trim)
  }
  private var kit: GymKit? {
    guard let frame = scene.frame, let cut = frame.outfit.flatMap(GymCut.init(rawValue:)),
          let fabric = frame.fabric, let trim = frame.trim else { return nil }
    return GymKit(cut: cut, name: "", fabric: fabric, trim: trim)
  }
  private var pin: OutfitPin? {
    guard let frame = scene.frame, let symbol = frame.pin, let color = frame.pinColor else { return nil }
    return OutfitPin(symbol: symbol, color: color)
  }

  var body: some View {
    GeometryReader { geometry in
      let size = geometry.size
      let side = min(size.width, size.height)
      let time = scene.date.timeIntervalSinceReferenceDate
      let frame = scene.frame
      let action = scene.action
      let portrait = CompanionPortrait(values: scene.snapshot?.values, face: scene.face, action: scene.sprite)
      let wash = action.flatMap { WashAction(rawValue: $0.rawValue) }
      ZStack {
        if let frame {
          if let holiday = frame.holiday {
            Text(holiday).font(.system(size: side * 0.26)).position(x: side * 0.16, y: size.height * 0.83)
          }
          if frame.snow {
            ForEach(0..<6) { i in
              Image(systemName: "snowflake").font(.system(size: side * (i.isMultiple(of: 2) ? 0.066 : 0.046)))
                .foregroundStyle(Color(red: 0.40, green: 0.62, blue: 0.70))
                .position(x: size.width * [0.11,0.19,0.77,0.91,0.85,0.07][i], y: size.height * [0.18,0.43,0.35,0.12,0.67,0.59][i])
            }
          }
          if !frame.plant.isEmpty {
            Text(frame.plant).font(.system(size: side * (action == .watering ? 0.28 : 0.14)))
              .position(x: size.width * 0.86, y: size.height * 0.88)
          }
        }
        if action == .hobby, let hobby = frame?.hobby {
          HobbySceneView(action: hobby, item: frame?.hobbyItem ?? "", progress: frame?.hobbyProgress(at: scene.date) ?? 0) {
            ZStack {
              portrait
              if let outfit {
                WeekdayClothes(pin: pin, outfit: outfit, action: "idle", physique: physique, posture: posture)
              }
            }
          }
        } else if action == .workout, let move = frame?.exercise.flatMap(Exercise.init(rawValue:)) {
          ExerciseView(move: move, phase: scene.exercisePhase, physique: physique, kit: kit, posture: posture)
            .aspectRatio(154.0/112.0, contentMode: .fit)
        } else if action == .lounge {
          LoungeView(juice: Juice(name: "果汁", symbol: frame?.juice ?? "🍊", color: frame?.juiceColor ?? "ECA545"),
                     sprite: portrait.sprite, phase: time * 0.2, outfit: outfit, pin: pin, physique: physique, posture: posture)
            .aspectRatio(180.0/108.0, contentMode: .fit)
        } else {
          ZStack {
            portrait
            if wash == nil, let outfit {
              WeekdayClothes(pin: pin, outfit: outfit, action: scene.sprite, physique: physique, posture: posture)
            }
            if let wash {
              WashProps(action: wash, phase: time)
                .offset(y: side * posture.headDrop(at: 0.45))
            }
          }.frame(width: side, height: side)
          if let frame, action == .eat || (!frame.dishes.isEmpty && wash == nil) {
            let foods = frame.dishes.isEmpty ? [frame.food ?? "🍽️"] : frame.dishes
            BuffetView(dishes: foods.map { BuffetDish(name: "", symbol: $0, reaction: "") },
                       time: time, name: frame.meal ?? "點心")
              .frame(width: side * 0.74, height: side * 0.29)
              .position(x: size.width * 0.56, y: size.height * 0.85)
          }
          if action == .study { prop("📖", side: side, size: size, x: 0.71, y: 0.85) }
          if action == .watering { prop("💧", side: side, size: size, x: 0.75, y: 0.68) }
          if action == .sleep {
            Image(systemName: "zzz").font(.system(size: side * 0.14, weight: .semibold))
              .foregroundStyle(.indigo).position(x: size.width * 0.73, y: size.height * 0.37)
          }
        }
        if let frame, !scene.isLastObservation {
          if let taste = frame.tasteSymbol, let expiry = frame.tasteUntil, scene.date < expiry {
            Text(taste).font(.system(size: side * 0.18)).padding(2).background(.regularMaterial, in: Circle())
              .position(x: size.width * 0.84, y: size.height * 0.28)
          }
          if frame.heartUntil.map({ scene.date < $0 }) == true {
            Image(systemName: "heart.fill").foregroundStyle(.pink).font(.system(size: side * 0.15))
              .position(x: size.width * 0.61, y: size.height * 0.13)
          }
          if let studying = frame.visitorStudying {
            CompanionPortrait(values: nil, action: "idle").frame(width: side * 0.31, height: side * 0.31)
              .overlay(alignment: .bottomTrailing) { if studying { Text("📖").font(.system(size: side * 0.10)) } }
              .position(x: size.width * 0.16, y: size.height * 0.57)
          }
        }
      }.frame(width: size.width, height: size.height)
    }.accessibilityElement(children: .ignore).accessibilityLabel(scene.label)
  }

  private func prop(_ symbol: String, side: Double, size: CGSize, x: Double, y: Double) -> some View {
    Text(symbol).font(.system(size: side * 0.23)).position(x: size.width * x, y: size.height * y)
  }
}
