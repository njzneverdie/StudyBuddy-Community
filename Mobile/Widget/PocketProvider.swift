import SwiftUI
import WidgetKit

struct PocketEntry: TimelineEntry {
  var date: Date
  var pet: CompanionSnapshot?
  var threshold: Date?
  var watching: Bool
  var face: FocusFace = .calm
  var replayDate: Date?
  var replayScene: CompanionScene? {
    guard let replayDate, var recorded = pet, let bake = recorded.values.lastBake else { return nil }
    recorded.values.scene = .init(frames: [bake.frame])
    recorded.values.stage = bake.stage ?? recorded.values.stage
    recorded.values.thinness = bake.thinness ?? recorded.values.thinness
    recorded.values.sick = bake.sick ?? recorded.values.sick
    return CompanionScene(snapshot: recorded, date: replayDate, face: .calm)
  }
  static func observationExpires(_ frame: CompanionSnapshot.Scene.Frame) -> Date {
    frame.endsAt.addingTimeInterval(TimeInterval(PhoneRules.shared.widgetRefreshMinutes) * 60)
  }

  var scene: CompanionScene {
    if face == .calm, let frame = pet?.values.scene?.frames.last, frame.renewable == true,
       date >= frame.endsAt, date < Self.observationExpires(frame) {
      // Freeze the last confirmed visual at the sample time. Never extend its live lease.
      return CompanionScene(snapshot: pet, date: frame.startsAt, face: .calm, isLastObservation: true)
    }
    return CompanionScene(snapshot: pet, date: date, face: face)
  }
}

enum PocketUsageTimeline {
  static var freshness: TimeInterval { CompanionUsage.widgetFreshness }

  static func transitions(_ usage: CompanionUsage?, after now: Date) -> Set<Date> {
    guard let usage else { return [] }
    let resets = (usage.chatGPT + usage.claude).compactMap(\.resetsAt)
    let ages = [usage.chatGPTCheckedAt, usage.claudeCheckedAt].compactMap { $0?.addingTimeInterval(freshness) }
    return Set((resets + ages).filter { $0 > now })
  }
}

struct PocketProvider: TimelineProvider {
  private static let interactionKey = "StudyBuddy.lastWidgetInteraction"

  static func recordInteraction() {
    guard Bundle.main.bundleURL.pathExtension == "appex", PhoneStore.usesUSB else { return }
    UserDefaults.standard.set(Date(), forKey: interactionKey)
  }

  private func recordTimeline(_ entry: PocketEntry, wide: Bool) {
    guard Bundle.main.bundleURL.pathExtension == "appex" else { return }
    let file = URL.cachesDirectory.appendingPathComponent("StudyBuddy.timeline-receipt.json")
    guard PhoneStore.usesUSB, let snapshot = entry.pet else {
      try? FileManager.default.removeItem(at: file)
      UserDefaults.standard.removeObject(forKey: Self.interactionKey)
      return
    }
    struct Receipt: Encodable {
      let generatedAt, updatedAt: Date
      let chatGPTCheckedAt, claudeCheckedAt: Date?
      let lastInteraction: Date?
      let action, hobby: String?
      let replay, wide, lastObservation: Bool
    }
    let scene = entry.replayScene ?? entry.scene
    let receipt = Receipt(generatedAt: entry.date, updatedAt: snapshot.updatedAt,
                          chatGPTCheckedAt: snapshot.values.usage?.chatGPTCheckedAt,
                          claudeCheckedAt: snapshot.values.usage?.claudeCheckedAt,
                          lastInteraction: UserDefaults.standard.object(forKey: Self.interactionKey) as? Date,
                          action: scene.action?.rawValue, hobby: scene.frame?.hobby?.rawValue,
                          replay: entry.replayScene != nil, wide: wide, lastObservation: scene.isLastObservation)
    try? JSONEncoder().encode(receipt).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }

  func placeholder(in context: Context) -> PocketEntry {
    PocketEntry(date: Date(), pet: nil, threshold: nil, watching: false)
  }

  func getSnapshot(in context: Context, completion: @escaping (PocketEntry) -> Void) {
    Task {
      let snapshot = await PhoneStore.latestSnapshot()
      completion(entries(at: Date(), snapshot: snapshot, wide: context.family == .systemMedium)[0])
    }
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<PocketEntry>) -> Void) {
    Task {
      let snapshot = await PhoneStore.latestSnapshot()
      let now = Date()
      let refresh = nextRefresh(after: now, snapshot: snapshot)
      let wide = context.family == .systemMedium
      let timelineEntries = entries(at: now, snapshot: snapshot, wide: wide)
      if let current = timelineEntries.first { recordTimeline(current, wide: wide) }
      completion(.init(entries: timelineEntries, policy: .after(refresh)))
    }
  }

  func nextRefresh(after now: Date, snapshot: CompanionSnapshot?) -> Date {
    let scene = nextSceneRefresh(after: now, snapshot: snapshot)
    guard let renewal = snapshot?.values.usage?.nextWidgetRenewal(after: now) else { return scene }
    return min(scene, renewal)
  }

  private func nextSceneRefresh(after now: Date, snapshot: CompanionSnapshot?) -> Date {
    let normal = Double(PhoneRules.shared.widgetRefreshMinutes) * 60
    let floor = min(normal, Double(PhoneRules.shared.foregroundRefreshSeconds))
    guard let scene = snapshot?.values.scene, let last = scene.frames.last else {
      return now.addingTimeInterval(normal)
    }
    // The expiry and retrospective label are already in the installed timeline.
    // A fresh observation can be read at the normal cadence without polling at every lease boundary.
    if last.renewable == true { return now.addingTimeInterval(normal) }
    let interval: TimeInterval
    if let frame = scene.frame(at: now) {
      interval = frame.endsAt.timeIntervalSince(now)
    } else if last.endsAt <= now {
      interval = 2 * now.timeIntervalSince(last.endsAt)
    } else {
      interval = scene.frames.first!.startsAt.timeIntervalSince(now)
    }
    return now.addingTimeInterval(min(normal, max(floor, interval)))
  }

  func entries(at now: Date, snapshot: CompanionSnapshot? = PhoneStore.snapshot,
               wide: Bool = false) -> [PocketEntry] {
    let replay = PhoneStore.bakeReplay(wide: wide)
    let reaction = PhoneStore.reaction
    let threshold = PhoneStore.hit
    let watching = PhoneStore.defaults.bool(forKey: "monitoring")
    var dates = Set(CompanionScene.transitions(after: now, snapshot: snapshot, reaction: reaction))
    dates.formUnion(PocketUsageTimeline.transitions(snapshot?.values.usage, after: now))
    if let last = snapshot?.values.scene?.frames.last, last.renewable == true {
      let deadline = PocketEntry.observationExpires(last)
      if deadline > now { dates.insert(deadline) }
    }
    if let replay, replay.applies(to: snapshot, at: now) {
      let length = replay.endsAt.timeIntervalSince(replay.startedAt)
      for fraction in [0.40, 0.78, 1.0] {
        let next = replay.startedAt.addingTimeInterval(length * fraction)
        if next > now { dates.insert(next) }
      }
      dates.insert(replay.endsAt)
    }
    return dates.sorted().map { date in
      var entry = PocketEntry(date: date, pet: snapshot, threshold: threshold, watching: watching,
                              face: reaction?.face(at: date) ?? .calm)
      if let replay, let bake = snapshot?.values.lastBake, replay.applies(to: snapshot, at: date) {
        let length = replay.endsAt.timeIntervalSince(replay.startedAt)
        let fraction = min(0.97, max(0.08, date.timeIntervalSince(replay.startedAt) / length))
        entry.replayDate = bake.frame.startsAt.addingTimeInterval(bake.frame.endsAt.timeIntervalSince(bake.frame.startsAt) * fraction)
      }
      return entry
    }
  }
}
