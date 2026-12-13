import Foundation

struct RecapSettings: Codable {
  var retainedWeeks, postcardPixels: Int
  var cropWidth, cropHeight, cropCenterY: Double
}

enum RecapEvent {
  case focus(TimeInterval), task, workout(String), dish(String), harvest
}

struct RecapDay: Codable, Equatable {
  var focusSeconds: TimeInterval = 0
  var tasks = 0, harvests = 0
  var workouts: [String: Int] = [:]
  var dishes: [String: Int] = [:]

  mutating func add(_ event: RecapEvent) {
    switch event {
    case let .focus(seconds): focusSeconds += seconds
    case .task: tasks += 1
    case .harvest: harvests += 1
    case let .workout(name): workouts[name, default: 0] += 1
    case let .dish(name): dishes[name, default: 0] += 1
    }
  }

  mutating func merge(_ other: Self) {
    focusSeconds += other.focusSeconds
    tasks += other.tasks
    harvests += other.harvests
    workouts.merge(other.workouts, uniquingKeysWith: +)
    dishes.merge(other.dishes, uniquingKeysWith: +)
  }

  static func minutesLabel(_ seconds: TimeInterval) -> String {
    seconds > 0 && seconds < 60 ? "<1" : String(Int(seconds / 60))
  }

  static func leaders(_ counts: [String: Int]) -> String {
    guard let highest = counts.values.max() else { return "尚無紀錄" }
    return counts.keys.filter { counts[$0] == highest }.sorted().joined(separator: "、")
  }
}

enum RecapCalendar {
  static var local: Calendar {
    var calendar = Calendar(identifier: .iso8601)
    calendar.timeZone = .current
    return calendar
  }
  static func key(_ date: Date, _ cal: Calendar) -> Int {
    let parts = cal.dateComponents([.year, .month, .day], from: date)
    return parts.year! * 10_000 + parts.month! * 100 + parts.day!
  }
  static func week(of date: Date, offset: Int, calendar: Calendar) -> [Date] {
    let monday = calendar.dateInterval(of: .weekOfYear, for: date)!.start
    let start = calendar.date(byAdding: .weekOfYear, value: offset, to: monday)!
    return (0..<7).map { calendar.date(byAdding: .day, value: $0, to: start)! }
  }
}

extension PetState {
  mutating func tally(_ event: RecapEvent, on date: Date, config: Config) {
    let cal = RecapCalendar.local
    let anchor = max(date, last)
    let weekStart = cal.dateInterval(of: .weekOfYear, for: anchor)!.start
    let oldest = cal.date(byAdding: .weekOfYear, value: 1 - config.recap.retainedWeeks, to: weekStart)!
    let cutoff = RecapCalendar.key(oldest, cal)
    let key = RecapCalendar.key(date, cal)
    guard key >= cutoff else { return }
    if recapDays == nil { recapDays = [:] }
    if recapDays?[key] == nil { recapDays = recapDays?.filter { $0.key >= cutoff } }
    recapDays?[key, default: RecapDay()].add(event)
  }

  mutating func tallyFocus(from start: Date, until end: Date, config: Config) {
    let cal = RecapCalendar.local
    var cursor = start
    while cursor < end {
      let boundary = min(cal.dateInterval(of: .day, for: cursor)!.end, end)
      tally(.focus(boundary.timeIntervalSince(cursor)), on: cursor, config: config)
      cursor = boundary
    }
  }
}
