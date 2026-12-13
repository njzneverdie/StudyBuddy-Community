import Foundation

struct WeeklyLife: Codable {
  var pins: [OutfitPin]
  var juices: [Juice]

  func pin(on date: Date, calendar: Calendar = .current) -> OutfitPin {
    let day = calendar.ordinality(of: .day, in: .era, for: date) ?? 1
    let mondayOffset = (calendar.component(.weekday, from: date) + 5) % 7
    let week = (day - mondayOffset) / 7
    return pins[(week + mondayOffset) % pins.count]
  }

  func chooseJuice(after name: String?) -> Juice {
    let others = juices.filter { $0.name != name }
    return (others.randomElement() ?? juices[0])
  }

  var outfits, alternates: [WeekdayOutfit]
  var gymKits: [GymKit]

  var closet: [(id: String, look: WeekdayOutfit)] {
    outfits.map { ("regular-\($0.weekday)", $0) } + alternates.map { ("alternate-\($0.weekday)", $0) }
  }
  var loungeStartMinute, loungeEndMinute: Int
  var delayMin, delayMax, loungeSeconds, previewSeconds, sipSeconds: Double

  var valid: Bool {
    !pins.isEmpty && !juices.isEmpty && Set(juices.map(\.name)).count == juices.count
      && (pins.map(\.color) + juices.map(\.color)).allSatisfy { $0.count == 6 && UInt32($0, radix: 16) != nil }
      && pins.allSatisfy { !$0.symbol.isEmpty } && juices.allSatisfy { !$0.name.isEmpty && !$0.symbol.isEmpty }
      && Set(outfits.map(\.weekday)) == Set(2...6) && outfits.count == 5
      && Set(alternates.map(\.weekday)).count == alternates.count
      && alternates.allSatisfy { (2...6).contains($0.weekday) }
      && !gymKits.isEmpty && Set(gymKits.map(\.cut.rawValue)).count == gymKits.count
      && gymKits.allSatisfy { kit in
        !kit.name.isEmpty && [kit.trim, kit.fabric].allSatisfy { $0.count == 6 && UInt32($0, radix: 16) != nil }
      }
      && (outfits + alternates).allSatisfy { outfit in
        !outfit.name.isEmpty && [outfit.fabric, outfit.trim].allSatisfy {
          $0.utf8.count == 6 && UInt32($0, radix: 16) != nil
        }
      }
      && (0..<1440).contains(loungeStartMinute)
      && (loungeStartMinute+1...1440).contains(loungeEndMinute)
      && delayMin > 0 && delayMax >= delayMin && loungeSeconds > 0 && previewSeconds > 0 && sipSeconds > 0
  }

  func outfit(on date: Date, calendar: Calendar = .current) -> WeekdayOutfit? {
    let day = calendar.component(.weekday, from: date)
    let ordinal = calendar.ordinality(of: .day, in: .era, for: date) ?? 1
    let mondayOffset = (day + 5) % 7
    if ((ordinal - mondayOffset) / 7).isMultiple(of: 2),
       let look = alternates.first(where: { $0.weekday == day }) { return look }
    return outfits.first { $0.weekday == day }
  }

  // Saturday and the following Sunday share a local calendar key across month/year boundaries.
  func weekend(at date: Date, calendar: Calendar = .current) -> Date? {
    let parts = calendar.dateComponents([.weekday, .hour, .minute], from: date)
    let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    guard (loungeStartMinute..<loungeEndMinute).contains(minute),
          parts.weekday == 7 || parts.weekday == 1 else { return nil }
    let day = calendar.startOfDay(for: date)
    return parts.weekday == 7 ? day : calendar.date(byAdding: .day, value: -1, to: day)
  }
}

extension Buddy {
  func outfit(on date: Date) -> WeekdayOutfit? {
    if let tryOn, date < tryOn.until { return tryOn.outfit }
    if let selected = state.dailyLook {
      if selected == "fur" { return nil }
      if let item = c.weeklyLife.closet.first(where: { $0.id == selected }) { return item.look }
    }
    return c.weeklyLife.outfit(on: date)
  }
  func changeClothes(to selection: String?, forGym: Bool) {
    if forGym {
      state.gymLook = selection
    } else {
      tryOn = nil
      state.dailyLook = selection
    }
    persist()
  }

  func gymKit(for rotation: Int) -> GymKit? {
    let kits = c.weeklyLife.gymKits
    if state.gymLook == "fur" { return nil }
    if let kit = kits.first(where: { $0.cut.rawValue == state.gymLook }) { return kit }
    let slot = max(0, rotation) % (kits.count + 1)
    return slot < kits.count ? kits[slot] : nil
  }

  func previewOutfit(_ outfit: WeekdayOutfit) {
    loungeUntil = nil
    tryOn = (outfit, Date().addingTimeInterval(c.weeklyLife.previewSeconds))
  }
  private func placeChair() {
    let half = min(c.width / 2, c.petSize * 1.12)
    x = min(c.width - half, max(half, x))
    wateringSince = nil
  }
  func previewLounge(now: Date = Date()) {
    guard exerciseIndex == nil, wash == nil else { return }
    tryOn = nil
    placeChair()
    approachingMeal = false
    loungeJuice = c.weeklyLife.chooseJuice(after: loungeJuice?.name ?? state.lastJuiceName)
    loungeIsPreview = true
    loungeUntil = now.addingTimeInterval(c.weeklyLife.previewSeconds)
  }

  func updateLounge(now: Date, visible: Bool) {
    let rules = c.weeklyLife
    if let tryOn, now >= tryOn.until { self.tryOn = nil }
    let weekend = rules.weekend(at: now)
    let priorityEvent = now.timeIntervalSince(ateAt) < (mealDish == nil ? c.eventDuration : c.dailyLife.eatingSeconds)
      || now.timeIntervalSince(levelAt) < c.eventDuration
    let eligible = taskCompanion.start == nil && weekend != nil && (activity == .neutral || activity == .idle) && !state.sick
      && c.dailyLife.meal(at: now) == nil && !priorityEvent && tryOn == nil
    if let end = loungeUntil {
      if now < end && visible && wash == nil && exerciseIndex == nil && (loungeIsPreview || eligible) { return }
      loungeUntil = nil
    }
    guard visible, wash == nil, exerciseIndex == nil, eligible, let weekend,
          state.lastLoungeWeekend != weekend else {
      nextLounge = nil
      return
    }
    guard let nextLounge, nextLounge.weekend == weekend else {
      self.nextLounge = (weekend, now.addingTimeInterval(Double.random(in: rules.delayMin...rules.delayMax)))
      return
    }
    guard now >= nextLounge.start else { return }
    self.nextLounge = nil
    loungeJuice = rules.chooseJuice(after: state.lastJuiceName)
    state.lastJuiceName = loungeJuice?.name
    loungeIsPreview = false
    loungeUntil = now.addingTimeInterval(rules.loungeSeconds)
    placeChair()
    if let juice = loungeJuice { record(juice.symbol, "躺在椅子上喝" + juice.name + "。", at: now) }
    state.lastLoungeWeekend = weekend
    persist()
  }
}
