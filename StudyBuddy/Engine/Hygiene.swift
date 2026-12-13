import Foundation

struct HygieneSettings: Codable {
  struct Step: Codable {
    var label: String
    var seconds: Double
  }
  struct Slot: Codable {
    var id: String
    var startMinute: Int
    var actions: [WashAction]
  }
  var schedule: [Slot]
  var graceMinutes: Int
  var motionSeconds: Double
  var brush, washFace, shower: Step
  func step(_ action: WashAction) -> Step {
    switch action {
    case .brush: return brush
    case .washFace: return washFace
    case .shower: return shower
    }
  }
  var valid: Bool {
    (1...1440).contains(graceMinutes) && motionSeconds > 0
      && Set(schedule.map(\.id)).count == schedule.count
      && schedule.allSatisfy { !$0.id.isEmpty && (0..<1440).contains($0.startMinute) && !$0.actions.isEmpty }
      && WashAction.allCases.allSatisfy { step($0).seconds > 0 && !step($0).label.isEmpty }
  }
  func occurrence(_ slot: Slot, at now: Date, calendar: Calendar = .current) -> Date? {
    let today = calendar.startOfDay(for: now)
    for offset in [0, -1] {
      guard let day = calendar.date(byAdding: .day, value: offset, to: today),
        let start = calendar.date(bySettingHour: slot.startMinute / 60, minute: slot.startMinute % 60,
                                  second: 0, of: day),
        start <= now, now.timeIntervalSince(start) < Double(graceMinutes) * 60
      else { continue }
      return day
    }
    return nil
  }
}

struct WashSession {
  enum Source { case schedule(id: String, day: Date), workout(Date), preview }
  var source: Source
  var actions: [WashAction]
  var index = 0
  var elapsed = 0.0
  var action: WashAction { actions[index] }
}

extension Buddy {
  func previewWash(_ actions: [WashAction]) {
    guard !actions.isEmpty, exerciseIndex == nil else { return }
    if let wash, case .preview = wash.source { self.wash = nil }
    guard wash == nil else { return }
    startWash(WashSession(source: .preview, actions: actions))
  }

  private func startWash(_ session: WashSession) {
    wash = session
    lastWashTick = nil
    wateringSince = nil
    approachingMeal = false
  }

  // Advance only while the scene can actually play on screen.
  func updateWash(now: Date, tick: Double, visible: Bool) {
    let settings = c.dailyLife.hygiene
    guard visible, exerciseIndex == nil else {
      lastWashTick = nil
      return
    }
    if lastWashTick == nil, let interrupted = wash {
      switch interrupted.source {
      case .schedule(let id, let day):
        if let slot = settings.schedule.first(where: { $0.id == id }),
           settings.occurrence(slot, at: now) != day { wash = nil }
      case .workout(let due):
        if now.timeIntervalSince(due) >= Double(settings.graceMinutes) * 60 { wash = nil }
      case .preview: break
      }
    }
    if var session = wash {
      if let last = lastWashTick {
        session.elapsed += max(0, min(tick - last, c.companion.clockSeconds * 2))
      }
      lastWashTick = tick
      guard session.elapsed >= settings.step(session.action).seconds else {
        wash = session
        return
      }
      session.index += 1
      if session.index < session.actions.count {
        session.elapsed = 0
        wash = session
        return
      }
      switch session.source {
      case .schedule(let id, let day):
        record("🫧", "完成了" + session.actions.map { settings.step($0).label }.joined(separator: "、") + "。", at: now)
        state.lastWashDays = (state.lastWashDays ?? [:]).merging([id: day]) { _, new in new }
        persist()
      case .workout(let due):
        record("🛁", "練完一組，洗了個澡。", at: now)
        if state.showerDueSince == due { state.showerDueSince = nil }
        persist()
      case .preview: break
      }
      wash = nil
      lastWashTick = nil
    }
    guard now.timeIntervalSince(ateAt) >= (mealDish == nil ? c.eventDuration : c.dailyLife.eatingSeconds)
    else { return }
    if let due = state.showerDueSince {
      if now.timeIntervalSince(due) < Double(settings.graceMinutes) * 60 && now >= due {
        startWash(WashSession(source: .workout(due), actions: [.shower]))
        lastWashTick = tick
        return
      }
      state.showerDueSince = nil
      persist()
    }
    for slot in settings.schedule {
      guard let day = settings.occurrence(slot, at: now), state.lastWashDays?[slot.id] != day else { continue }
      startWash(WashSession(source: .schedule(id: slot.id, day: day), actions: slot.actions))
      lastWashTick = tick
      return
    }
  }
}
