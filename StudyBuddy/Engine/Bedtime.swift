import Foundation

struct BedtimeSettings: Codable {
  var dreamWindowMinutes: Int
  var foldedWidth, foldedHeight, spreadWidth, spreadHeight: Double
  var tuckedMessage, genericDream: String
  var dreams: [String: String]

  var valid: Bool {
    (1...1440).contains(dreamWindowMinutes)
      && [foldedWidth, foldedHeight, spreadWidth, spreadHeight].allSatisfy { $0 > 0 && $0 <= 1 }
      && !tuckedMessage.isEmpty && !genericDream.isEmpty
      && dreams.allSatisfy { !$0.key.isEmpty && !$0.value.isEmpty }
  }
}

// Identify each sleep by the local civil date on which the pet wakes up.
enum BedtimeClock {
  static func night(at now: Date, start: Int, end: Int, calendar: Calendar) -> Int? {
    let hour = calendar.component(.hour, from: now)
    if start < end {
      return (start..<end).contains(hour) ? RecapCalendar.key(now, calendar) : nil
    }
    if hour < end { return RecapCalendar.key(now, calendar) }
    guard hour >= start, let next = calendar.date(byAdding: .day, value: 1, to: now) else { return nil }
    return RecapCalendar.key(next, calendar)
  }

  static func morning(at now: Date, end: Int, minutes: Int, calendar: Calendar) -> Int? {
    // Search from the start of each local day to handle skipped and repeated wake hours.
    let today = calendar.startOfDay(for: now)
    guard let yesterday = calendar.date(byAdding: .day, value: -1, to: today) else { return nil }
    for day in [today, yesterday] {
      guard let wake = calendar.date(bySettingHour: end, minute: 0, second: 0, of: day),
            let close = calendar.date(byAdding: .minute, value: minutes, to: wake),
            now >= wake, now < close else { continue }
      return RecapCalendar.key(wake, calendar)
    }
    return nil
  }

  static func dream(on now: Date, notes: [LifeNote], settings: BedtimeSettings,
                    calendar: Calendar) -> String {
    let today = calendar.startOfDay(for: now)
    guard let yesterday = calendar.date(byAdding: .day, value: -1, to: today) else { return settings.genericDream }
    // Journal prose can include user-specific task names. Only the symbol selects a configured line.
    for entry in notes.reversed() where entry.date >= yesterday && entry.date < today {
      if let line = settings.dreams[entry.symbol] { return line }
    }
    return settings.genericDream
  }
}

enum BedtimeScene {
  case awake, offered, covered, quietSleep

  var isSleeping: Bool { self == .covered || self == .quietSleep }
}

extension Buddy {
  private var bedtimeFocus: Bool { activity == .study || (taskCompanion.session != nil && !taskCompanion.paused) }

  func bedtimeScene(at now: Date, calendar: Calendar = RecapCalendar.local) -> BedtimeScene {
    guard let night = BedtimeClock.night(at: now, start: c.sleepStart, end: c.sleepEnd, calendar: calendar),
          !(taskCompanion.start != nil && taskCompanion.session?.painting != nil),
          !state.sick, hobby == nil, wash == nil, loungeUntil == nil, exerciseIndex == nil,
          tryOn.map({ now < $0.until }) != true, tasteInvitation.map({ now < $0.expiresAt }) != true,
          c.dailyLife.meal(at: now) == nil, !approachingMeal,
          now.timeIntervalSince(ateAt) >= (mealDish == nil ? c.eventDuration : c.dailyLife.eatingSeconds),
          now.timeIntervalSince(levelAt) >= c.eventDuration else { return .awake }
    if activity == .distraction || phoneReaction.map({ $0.face(at: now) != .calm }) == true { return .awake }
    if state.blanketNight == night { return .covered }
    if bedtimeFocus { return .quietSleep }
    return .offered
  }

  func bedtimeBlanketHitRect(at now: Date) -> CGRect? {
    guard bedtimeScene(at: now) == .offered else { return nil }
    let size = c.petSize, width = size * c.bedtime.foldedWidth, height = size * c.bedtime.foldedHeight
    let dog = CGRect(x: x - size / 2, y: 0, width: size, height: size)
    let space = CGRect(x: 0, y: 0, width: c.width, height: c.height)
    let sides = x < c.width / 2 ? [dog.maxX, dog.minX - width] : [dog.minX - width, dog.maxX]
    var positions = sides
    let guest = visitorRect
    if let guest { positions += [guest.maxX, guest.minX - width] }
    for left in positions {
      let rect = CGRect(x: left, y: 0, width: width, height: height)
      if space.contains(rect), dog.intersection(rect).width <= 0,
         (guest?.intersection(rect).width ?? 0) <= 0 { return rect }
    }
    // A narrow panel may have no free floor beside the dog and its guest.
    let left = min(max(0, sides[0]), c.width - width)
    let bottom = min(c.height - height, max(dog.maxY, guest?.maxY ?? 0))
    return CGRect(x: left, y: bottom, width: width, height: height)
  }

  @discardableResult
  func tuckBlanket(at now: Date = Date(), calendar: Calendar = RecapCalendar.local) -> Bool {
    guard bedtimeScene(at: now, calendar: calendar) == .offered,
          let night = BedtimeClock.night(at: now, start: c.sleepStart, end: c.sleepEnd, calendar: calendar) else { return false }
    state.blanketNight = night
    bedtimeSpeech(c.bedtime.tuckedMessage, at: now)
    persist()
    return true
  }

  @discardableResult
  func tellMorningDream(at now: Date = Date(), calendar: Calendar = RecapCalendar.local) -> Bool {
    guard !bedtimeFocus, let night = state.blanketNight, state.dreamToldNight != night,
          BedtimeClock.night(at: now, start: c.sleepStart, end: c.sleepEnd, calendar: calendar) == nil,
          BedtimeClock.morning(at: now, end: c.sleepEnd, minutes: c.bedtime.dreamWindowMinutes, calendar: calendar) == night else { return false }
    state.dreamToldNight = night
    bedtimeSpeech(BedtimeClock.dream(on: now, notes: state.notes ?? [], settings: c.bedtime, calendar: calendar), at: now)
    persist()
    return true
  }

  private func bedtimeSpeech(_ text: String, at now: Date) {
    bubble = text
    bubbleEnd = now.addingTimeInterval(c.bubbleDuration)
    nextBubble = bubbleEnd.addingTimeInterval(c.bubbleMin)
  }
}
