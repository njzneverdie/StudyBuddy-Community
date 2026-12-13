import SwiftUI
import WidgetKit

enum PocketHomeEntry: TimelineEntry {
  case pet(PocketEntry)
  case classroom(ClassroomWidgetEntry, CompanionUsage?)

  var date: Date {
    switch self {
    case .pet(let entry): return entry.date
    case .classroom(let entry, _): return entry.date
    }
  }
}

// Keep the original kind so widgets already on the Home Screen follow classroom membership.
struct PocketHomeProvider: TimelineProvider {
  private let pet = PocketProvider()
  private let classroom = ClassroomWidgetProvider()

  func placeholder(in context: Context) -> PocketHomeEntry { .pet(pet.placeholder(in: context)) }

  func getSnapshot(in context: Context, completion: @escaping (PocketHomeEntry) -> Void) {
    let local = ClassroomWidgetEntry.local()
    if !context.isPreview, local.status != .idle, local.status != .closed { completion(.classroom(local, PhoneStore.snapshot?.values.usage)) }
    else { pet.getSnapshot(in: context) { completion(.pet($0)) } }
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<PocketHomeEntry>) -> Void) {
    func petTimeline() {
      pet.getTimeline(in: context) { timeline in
        completion(.init(entries: timeline.entries.map(PocketHomeEntry.pet), policy: timeline.policy))
      }
    }
    guard ClassroomWidgetStore.room != nil else { petTimeline(); return }
    classroom.getTimeline(in: context) { timeline in
      guard ClassroomWidgetStore.room != nil, let first = timeline.entries.first,
            first.status != .closed, first.status != .idle else { petTimeline(); return }
      Task { @MainActor in
        let usage = await PhoneStore.latestSnapshot()?.values.usage
        guard ClassroomWidgetStore.room?.memberID == first.memberID,
              ClassroomWidgetStore.room?.roster.generation == first.roster?.generation else {
          petTimeline()
          return
        }
        completion(.init(entries: Self.classroomEntries(timeline.entries, usage: usage), policy: timeline.policy))
      }
    }
  }
  static func classroomEntries(_ entries: [ClassroomWidgetEntry], usage: CompanionUsage?) -> [PocketHomeEntry] {
    guard let first = entries.first else { return [] }
    let resets = PocketUsageTimeline.transitions(usage, after: first.date)
    return resets.union(entries.map(\.date)).sorted().map { date in
      let room = entries.last { $0.date <= date } ?? first
      return .classroom(.init(date: date, memberID: room.memberID, roster: room.roster, status: room.status), usage)
    }
  }
}

struct PocketClassroomContent: View {
  let family: WidgetFamily
  let entry: ClassroomWidgetEntry
  let usage: CompanionUsage?

  @ViewBuilder var body: some View {
    if let usage {
      if family == .systemMedium {
        HStack(spacing: 10) {
          ClassroomWidgetContent(entry: entry, small: true)
          Divider()
          PocketUsageView(usage: usage, date: entry.date, compact: false)
        }
      } else {
        VStack(alignment: .leading, spacing: 4) {
          let peers = entry.memberID.flatMap { entry.roster?.studyingPeers(excluding: $0) } ?? 0
          let historical = entry.status == .stale || entry.status == .offline
          Label("自習教室", systemImage: "book.pages.fill").font(.caption.bold())
          Text(historical ? "上次在讀 · \(peers) 位同學" : "\(peers) 位同學在讀書")
            .font(.system(size: 10)).foregroundStyle(.secondary)
          PocketUsageView(usage: usage, date: entry.date, compact: true)
        }
        .foregroundStyle(ClassroomWidgetInk.dark).privacySensitive()
      }
    } else {
      ClassroomWidgetView(entry: entry)
    }
  }
}

private struct PocketHomeEntryView: View {
  @Environment(\.widgetFamily) private var family
  let entry: PocketHomeEntry

  @ViewBuilder var body: some View {
    switch entry {
    case .pet(let pet):
      PocketWidgetContent(entry: pet, wide: family == .systemMedium)
        .containerBackground(for: .widget) { Color(red: 0.90, green: 0.94, blue: 0.86) }
    case .classroom(let classroom, let usage):
      PocketClassroomContent(family: family, entry: classroom, usage: usage)
        .widgetURL(ClassroomWidgetStore.deepLink)
        .containerBackground(for: .widget) { ClassroomWidgetInk.paper }
    }
  }
}

struct PocketWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: PhoneStore.widget, provider: PocketHomeProvider()) { entry in
      PocketHomeEntryView(entry: entry)
    }
    .configurationDisplayName("吉娃娃的近況").description("查看桌寵、ChatGPT 和 Claude 剩餘額度與重設時間。入座時顯示自習教室。")
    .supportedFamilies([.systemSmall, .systemMedium])
    .classroomPushUpdates()
  }
}

@main struct StudyBuddyWidgets: WidgetBundle {
  var body: some Widget {
    PocketWidget()
    ClassroomWidget()
  }
}
