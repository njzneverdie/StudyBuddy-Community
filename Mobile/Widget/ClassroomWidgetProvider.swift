import Foundation
import WidgetKit

struct ClassroomWidgetEntry: TimelineEntry {
  enum Status { case idle, recent, stale, offline, closed }
  let date: Date
  let memberID: UUID?
  let roster: ClassroomWidgetRoster?
  let status: Status

  static func local(at date: Date = Date(), offline: Bool = false) -> Self {
    guard let room = ClassroomWidgetStore.room else {
      return .init(date: date, memberID: nil, roster: nil, status: .idle)
    }
    return display(room: room, roster: ClassroomWidgetStore.newest(room), at: date, offline: offline)
  }

  static func display(room: ClassroomWidgetRoom, roster: ClassroomWidgetRoster, at date: Date, offline: Bool) -> Self {
    let age = date.timeIntervalSince(roster.updatedAt)
    let status: Status
    if roster.closed { status = .closed }
    else if offline { status = .offline }
    else if age >= TimeInterval(ClassroomRules.shared.awayAfterSeconds) || age < 0 { status = .stale }
    else { status = .recent }
    return .init(date: date, memberID: room.memberID, roster: roster, status: status)
  }
}

struct ClassroomWidgetProvider: TimelineProvider {
  func placeholder(in context: Context) -> ClassroomWidgetEntry { .example }

  func getSnapshot(in context: Context, completion: @escaping (ClassroomWidgetEntry) -> Void) {
    completion(context.isPreview ? .example : .local())
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<ClassroomWidgetEntry>) -> Void) {
    Task { @MainActor in
      #if os(iOS) && !STUDYBUDDY_PERSONAL
      async let registration: Void = Self.retrySubscription()
      #endif
      let entry = await Self.refresh()
      var entries = [entry]
      if entry.status == .recent, let room = ClassroomWidgetStore.room, let roster = entry.roster,
         room.roster.generation == roster.generation {
        let expires = roster.updatedAt.addingTimeInterval(TimeInterval(ClassroomRules.shared.awayAfterSeconds))
        if expires > entry.date { entries.append(.display(room: room, roster: roster, at: expires, offline: false)) }
      }
      let next = entry.date.addingTimeInterval(TimeInterval(PhoneRules.shared.classroomWidgetRefreshMinutes * 60))
      completion(Timeline(entries: entries, policy: entry.status == .idle ? .never : .after(next)))
      #if os(iOS) && !STUDYBUDDY_PERSONAL
      await registration
      #endif
    }
  }

  #if os(iOS) && !STUDYBUDDY_PERSONAL
  @MainActor private static func retrySubscription() async {
    if #available(iOS 26.0, *) {
      await ClassroomWidgetSubscription.shared.retry(readToken: { await WidgetCenter.shared.currentPushInfo?.token },
                                                      send: ClassroomWidgetSubscription.send)
    }
  }
  #endif

  @MainActor private static func refresh() async -> ClassroomWidgetEntry {
    let result = await ClassroomWidgetStore.refresh()
    return .local(offline: result == .offline)
  }
}
