import Foundation
import Combine

struct TaskStart: Codable, Equatable {
  let date: Date
  var announced = false
  var focusMinutes: Int?
  var queued: Bool?
  var skipped: Bool?
  var nativeStartConfirmed: Bool?

  func isDue(at now: Date) -> Bool {
    guard !announced, date <= now else { return false }
    if let focusMinutes {
      return now < date.addingTimeInterval(TimeInterval(focusMinutes) * 60)
    }
    return Calendar.current.isDate(date, inSameDayAs: now)
  }

  static func components(_ date: Date) -> DateComponents {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    var parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
    parts.calendar = calendar
    parts.timeZone = calendar.timeZone
    return parts
  }
}

struct PlannedSession: Codable, Equatable {
  let taskID: String
  var title: String
  let goalSeconds: TimeInterval
  var earned: TimeInterval = 0
  var openEnded: Bool?
  var painting: SessionPainting?
}

final class TaskCompanion: ObservableObject {
  enum Finish { case target, user, source }
  @Published private(set) var session: PlannedSession?
  @Published private(set) var paused = true
  @Published private(set) var start: TimeInterval?
  var makePainting: (() -> SessionPainting?)?
  var onChange: (() -> Void)?
  var onFinish: ((PlannedSession, Finish) -> Void)?

  init(saved: PlannedSession? = nil) { session = saved }

  func earned(at now: TimeInterval) -> TimeInterval {
    guard let session else { return 0 }
    let measured = session.earned + (start.map { max(0, now - $0) } ?? 0)
    return session.openEnded == true ? measured : min(session.goalSeconds, measured)
  }
  func snapshot(at now: TimeInterval) -> PlannedSession? {
    guard var copy = session else { return nil }
    copy.earned = earned(at: now)
    return copy
  }
  func begin(id: String, title: String, minutes: Int, now: TimeInterval, activity: Activity) {
    guard session == nil, minutes > 0 else { return }
    startSession(PlannedSession(taskID: id, title: title, goalSeconds: Double(minutes) * 60), now: now, activity: activity)
  }

  func beginPainting(title: String, now: TimeInterval, activity: Activity) {
    guard session == nil else { return }
    startSession(PlannedSession(taskID: UUID().uuidString, title: title, goalSeconds: 0, openEnded: true), now: now, activity: activity)
  }

  private func startSession(_ draft: PlannedSession, now: TimeInterval, activity: Activity) {
    var draft = draft
    draft.painting = makePainting?()
    session = draft
    paused = false
    update(now: now, activity: activity)
    onChange?()
  }

  // Use monotonic time. Only the measured duration is written to disk.
  func update(now: TimeInterval, activity: Activity?) {
    guard let current = session else { return }
    if current.openEnded != true && earned(at: now) >= current.goalSeconds { finish(.target, now: now); return }
    let eligible = !paused && (activity == .study || activity == .neutral)
    if eligible, start == nil {
      if session?.painting == nil { session?.painting = makePainting?() }
      start = now
    }
    if !eligible, start != nil {
      session = snapshot(at: now)
      start = nil
      onChange?()
    }
  }
  func setPaused(_ value: Bool, now: TimeInterval, activity: Activity) {
    guard session != nil, paused != value else { return }
    paused = value
    update(now: now, activity: activity)
    onChange?()
  }
  func finish(_ reason: Finish, now: TimeInterval) {
    guard let final = snapshot(at: now) else { return }
    start = nil
    session = nil
    paused = true
    onFinish?(final, final.openEnded != true && final.earned >= final.goalSeconds ? .target : reason)
    onChange?()
  }
  func discard(id: String) {
    guard session?.taskID == id else { return }
    start = nil
    session = nil
    paused = true
    onChange?()
  }

  func reconcile(id: String, title: String, completed: Bool, now: TimeInterval) {
    guard session?.taskID == id else { return }
    if session?.title != title { session?.title = title; onChange?() }
    if completed { finish(.source, now: now) }
  }
}
