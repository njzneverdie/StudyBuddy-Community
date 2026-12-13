import Foundation

struct AgendaEntry: Identifiable {
  enum Phase: Equatable { case upcoming, available, completed, past }
  enum Kind { case meal, wash, lounge }
  let id: String
  let title, detail, icon: String
  let kind: Kind
  let start, end: Date
  let phase: Phase

  var status: String {
    switch phase {
    case .completed: return "已完成"
    case .past: return "時段已過"
    case .upcoming: return "稍後"
    case .available:
      switch kind {
      case .meal: return "供餐中"
      case .wash: return "盥洗時段"
      case .lounge: return "休假時段"
      }
    }
  }
}

extension Config {
  func agenda(at now: Date, state: PetState, calendar cal: Calendar = .current) -> [AgendaEntry] {
    let today = cal.startOfDay(for: now)
    var entries: [AgendaEntry] = []
    func wallTime(_ minute: Int, on day: Date) -> Date {
      if minute == 1440 { return cal.date(byAdding: .day, value: 1, to: day)! }
      return cal.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: day)!
    }
    func phase(start: Date, available: Bool, completed: Bool) -> AgendaEntry.Phase {
      if completed { return .completed }
      if available { return .available }
      return now < start ? .upcoming : .past
    }

    for meal in dailyLife.meals {
      let activeDay = meal.occurrence(at: now, calendar: cal)
      var days = [today]
      if let activeDay, activeDay < today { days.insert(activeDay, at: 0) }
      for day in days {
        let nextDay = meal.endMinute < meal.startMinute ? cal.date(byAdding: .day, value: 1, to: day)! : day
        let start = wallTime(meal.startMinute, on: day)
        let previous = state.lastMeals?[meal.id] ??
          (meal.id == "dinner" ? state.lastDinner.flatMap { meal.occurrence(at: $0, calendar: cal) } : nil)
        let finished = previous.map { cal.isDate($0, inSameDayAs: day) } ?? false
        var dishes = meal.dishes.map(\.name)
        if activeDay == day, (state.basket ?? 0) > 0 { dishes.append(journal.crop.name + "（自家收成）") }
        entries.append(.init(id: "meal/" + meal.id + "/" + String(RecapCalendar.key(day, cal)),
                             title: meal.name, detail: dishes.joined(separator: "、"), icon: "fork.knife",
                             kind: .meal, start: start, end: wallTime(meal.endMinute, on: nextDay),
                             phase: phase(start: start, available: activeDay == day, completed: finished)))
      }
    }
    let hygiene = dailyLife.hygiene
    for slot in hygiene.schedule {
      let activeDay = hygiene.occurrence(slot, at: now, calendar: cal)
      var days = [today]
      if let activeDay, activeDay < today { days.insert(activeDay, at: 0) }
      for day in days {
        let start = wallTime(slot.startMinute, on: day)
        let finished = state.lastWashDays?[slot.id].map { cal.isDate($0, inSameDayAs: day) } ?? false
        entries.append(.init(id: "wash/" + slot.id + "/" + String(RecapCalendar.key(day, cal)),
                             title: slot.actions.map { hygiene.step($0).label }.joined(separator: "、"), detail: "",
                             icon: slot.actions.contains(.shower) ? "shower" : "drop", kind: .wash, start: start,
                             end: start.addingTimeInterval(Double(hygiene.graceMinutes) * 60),
                             phase: phase(start: start, available: activeDay == day, completed: finished)))
      }
    }
    let weekday = cal.component(.weekday, from: now)
    if weekday == 1 || weekday == 7 {
      let saturday = weekday == 7 ? today : cal.date(byAdding: .day, value: -1, to: today)!
      let start = wallTime(weeklyLife.loungeStartMinute, on: today)
      let finished = state.lastLoungeWeekend.map { cal.isDate($0, inSameDayAs: saturday) } ?? false
      entries.append(.init(id: "weekend", title: "週末曬太陽", detail: finished ? "這個週末已經休假過。" : "有空時，牠可能會搬出躺椅喝果汁。",
                           icon: "sun.max", kind: .lounge, start: start, end: wallTime(weeklyLife.loungeEndMinute, on: today),
                           phase: phase(start: start, available: weeklyLife.weekend(at: now, calendar: cal) != nil, completed: finished)))
    }
    return entries.sorted { ($0.start, $0.id) < ($1.start, $1.id) }
  }
}
