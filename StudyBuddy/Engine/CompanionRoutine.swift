import Foundation

struct CompanionSettings: Codable {
  struct Holiday: Codable {
    var month, firstDay, lastDay: Int
    var symbol: String
    var effect: String?
  }
  var focusSeconds, repSeconds, clockSeconds: Double
  var reps: Int
  var headMin, headHalfWidth, heartSeconds, firstVisitSeconds, visitInterval, wateringSeconds,
    gardenX: Double
  var plants: [String]
  var holidays: [Holiday]
  func holiday(on date: Date) -> Holiday? {
    let parts = Calendar.current.dateComponents([.month, .day], from: date)
    return holidays.first {
      $0.month == parts.month && $0.firstDay <= parts.day! && parts.day! <= $0.lastDay
    }
  }
}

// One continuous study interval buys one set. Partial sets are session-local.
struct FocusSet {
  private(set) var start: TimeInterval?
  mutating func update(studying: Bool, now: TimeInterval, settings: CompanionSettings) -> Bool {
    guard studying else {
      start = nil
      return false
    }
    guard let start else {
      self.start = now
      return false
    }
    let duration = settings.focusSeconds + settings.repSeconds * Double(settings.reps)
    guard now - start >= duration else { return false }
    self.start = now
    return true
  }
  func elapsed(_ now: TimeInterval) -> Double { start.map { max(0, now - $0) } ?? 0 }
  func rep(_ now: TimeInterval, _ c: CompanionSettings) -> Int? {
    let lift = elapsed(now) - c.focusSeconds
    return start != nil && lift >= 0 ? min(c.reps, 1 + Int(lift / c.repSeconds)) : nil
  }
}
