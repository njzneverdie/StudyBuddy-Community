import Foundation

struct LifeNote: Codable, Identifiable, Equatable {
  var id = UUID()
  var date: Date
  var symbol, text: String
}

struct JournalSettings: Codable {
  var limit, basketCapacity: Int
  var crop: DailyLife.Dish
}

extension Buddy {
  func record(_ symbol: String, _ text: String, at date: Date = Date()) {
    var entries = state.notes ?? []
    entries.append(LifeNote(date: date, symbol: symbol, text: text))
    state.notes = Array(entries.suffix(c.journal.limit))
  }

  var cropIsRipe: Bool { (state.gardenVisits ?? 0) >= c.companion.plants.count - 1 }
  var canHarvest: Bool { cropIsRipe && (state.basket ?? 0) < c.journal.basketCapacity }
  var cropRect: CGRect {
    let width = c.petSize * c.recap.cropWidth, height = c.petSize * c.recap.cropHeight
    return CGRect(x: c.width * c.companion.gardenX - width / 2,
                  y: c.petSize * c.recap.cropCenterY - height / 2, width: width, height: height)
  }

  @discardableResult func harvest(at now: Date, byHand: Bool) -> Bool {
    guard canHarvest else { return false }
    state.basket = (state.basket ?? 0) + 1
    state.gardenVisits = 0
    state.tally(.harvest, on: now, config: c)
    record(c.journal.crop.symbol, (byHand ? "一起採收了" : "從盆栽採收了") + c.journal.crop.name + "。", at: now)
    if byHand {
      wateringSince = nil
      nextVisit = now.addingTimeInterval(c.companion.visitInterval)
      persist()
    }
    return true
  }

  func finishWatering(at now: Date) {
    if cropIsRipe { harvest(at: now, byHand: false) }
    else { state.gardenVisits = (state.gardenVisits ?? 0) + 1 }
  }

  func phoneValues(shareWeek: Bool, on date: Date = Date()) -> CompanionSnapshot.Values {
    var values = snapshotValues
    if values.lastBake?.valid(asOf: date) == false { values.lastBake = nil }
    guard shareWeek else { return values }
    let cal = RecapCalendar.local
    let dates = RecapCalendar.week(of: date, offset: 0, calendar: cal)
    let days = dates.compactMap { state.recapDays?[RecapCalendar.key($0, cal)] }
    guard !days.isEmpty else { return values }
    let totals = days.reduce(into: RecapDay()) { $0.merge($1) }
    let monday = cal.dateComponents([.year, .month, .day], from: dates[0])
    values.week = .init(startsOn: String(format: "%04d-%02d-%02d", monday.year!, monday.month!, monday.day!),
                        minutes: Int(totals.focusSeconds / 60), tasks: totals.tasks,
                        sets: totals.workouts.values.reduce(0, +), harvests: totals.harvests)
    return values
  }

  var snapshotValues: CompanionSnapshot.Values {
    func percent(_ value: Double) -> Int { Int((min(1, max(0, value / c.maximum)) * 100).rounded()) }
    return .init(stage: state.stage(c), sets: state.completedSets ?? 0, harvest: state.basket ?? 0,
                 food: percent(state.food), mood: percent(state.mood),
                 thinness: (state.thinness * 100).rounded() / 100, sick: state.sick,
                 lastBake: state.lastBake)
  }
}
