import Foundation

enum StatEngine {
  static func boundary(_ date: Date, hour: Int) -> Date {
    let cal = Calendar.current
    return cal.date(bySettingHour: hour, minute: 0, second: 0, of: cal.startOfDay(for: date))!
  }
  static func day(_ date: Date, _ c: Config) -> Date {
    let today = boundary(date, hour: c.sleepEnd)
    return date >= today
      ? today
      : boundary(Calendar.current.date(byAdding: .day, value: -1, to: date)!, hour: c.sleepEnd)
  }
  static func clamp(_ s: inout PetState, _ c: Config) {
    s.food = min(c.maximum, max(0, s.food))
    s.mood = min(c.maximum, max(0, s.mood))
    s.xp = max(0, s.xp)
  }
  static func closeDay(_ s: inout PetState, _ c: Config) {
    let cal = Calendar.current
    let counts = s.taskCounts(on: s.day, config: c)
    s.counts.removeValue(forKey: cal.startOfDay(for: s.day))
    let rest = c.restDays.contains(cal.component(.weekday, from: s.day))
    let met =
      s.studyMinutes >= c.goal
      || counts.done >= counts.requiredCompletions(c)
    if let condition = s.bodyCondition, !rest, !s.partialFirst,
      s.day > day(condition.trackedSince, c), s.studyMinutes == 0, counts.done == 0,
      condition.lastTaskDay.map({ !cal.isDate($0, inSameDayAs: s.day) }) ?? true
    {
      let newThinness = min(1, s.thinness + c.bodyCondition.lossPerInactiveDay)
      s.bodyCondition?.thinness = newThinness
    }
    if !rest && (met || !s.partialFirst) {
      s.misses = met ? 0 : s.misses + 1
      s.successes = met ? s.successes + 1 : 0
      if s.misses >= c.sickDays { s.sick = true }
      if s.successes >= c.recoveryDays { s.sick = false }
      if s.sick { s.xp = max(0, s.xp - c.sickLoss) }
    }
    s.partialFirst = false
    s.studyMinutes = 0
    let tomorrow = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: s.day))!
    s.day = boundary(tomorrow, hour: c.sleepEnd)
  }
  static func roll(_ s: inout PetState, to t: Date, config c: Config) {
    let target = day(t, c)
    while s.day < target { closeDay(&s, c) }
  }
  static func advance(
    _ s: inout PetState, until now: Date, activity: Activity?, config c: Config,
    offlineFloor: Date? = nil
  ) {
    s.beginBodyTracking(at: now)
    guard now > s.last else { return }
    var t =
      activity == nil
      ? min(now, max(s.last, offlineFloor ?? now.addingTimeInterval(-c.offlineHours * 3600)))
      : s.last
    while t < now {
      roll(&s, to: t, config: c)
      let end = min(now, Calendar.current.dateInterval(of: .minute, for: t)!.end)
      let minutes = end.timeIntervalSince(t) / 60
      let hour = Calendar.current.component(.hour, from: t)
      let asleep =
        c.sleepStart < c.sleepEnd
        ? (c.sleepStart..<c.sleepEnd).contains(hour) : hour >= c.sleepStart || hour < c.sleepEnd
      let rest = c.restDays.contains(Calendar.current.component(.weekday, from: day(t, c)))
      if !asleep {
        s.food -= c.foodDecay * minutes / 60
        if !rest { s.mood -= c.moodDecay * minutes / 60 }
      }
      if activity == .study {
        s.studyMinutes += minutes
        if let condition = s.bodyCondition, end > condition.trackedSince {
          let trackedMinutes = end.timeIntervalSince(max(t, condition.trackedSince)) / 60
          s.recoverBody(by: trackedMinutes * c.bodyCondition.recoveryPerStudyMinute)
        }
        s.mood += c.studyMood * minutes
        if s.food >= c.trainingMinimum && !s.sick { s.xp += c.studyXP * minutes }
      } else if activity == .distraction && !rest && !asleep {
        s.mood -= c.distractionLoss * minutes
      }
      clamp(&s, c)
      t = end
    }
    roll(&s, to: now, config: c)
    if activity == .study { s.tallyFocus(from: s.last, until: now, config: c) }
    s.last = now
  }
}
