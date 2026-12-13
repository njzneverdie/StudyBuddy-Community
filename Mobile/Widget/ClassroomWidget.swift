import SwiftUI
import WidgetKit

#if !STUDYBUDDY_PERSONAL
@available(iOS 26.0, *)
private struct ClassroomWidgetPushHandler: WidgetPushHandler {
  func pushTokenDidChange(_ pushInfo: WidgetPushInfo, widgets: [WidgetInfo]) {
    let installed = widgets.contains { $0.kind == PhoneStore.widget || $0.kind == ClassroomWidgetStore.kind }
    let subscription = ClassroomWidgetSubscription.shared
    if let delivery = subscription.callback(token: pushInfo.token, installed: installed) {
      ClassroomWidgetWake.shared.enqueue(delivery.wakeID)
      Task { await subscription.deliver(delivery, send: ClassroomWidgetSubscription.send) }
    }
  }
}
#endif

extension WidgetConfiguration {
  @MainActor func classroomPushUpdates() -> some WidgetConfiguration {
    #if !STUDYBUDDY_PERSONAL
    if #available(iOS 26.0, *) {
      return pushHandler(ClassroomWidgetPushHandler.self)
        .onBackgroundURLSessionEvents(matching: ClassroomWidgetWake.identifier) { _, completion in
          ClassroomWidgetWake.shared.restore(completion: completion)
        }
    }
    #endif
    return self
  }
}

struct ClassroomWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: ClassroomWidgetStore.kind, provider: ClassroomWidgetProvider()) { entry in
      ClassroomWidgetView(entry: entry)
        .widgetURL(ClassroomWidgetStore.deepLink)
        .containerBackground(for: .widget) { ClassroomWidgetInk.paper }
    }
    .configurationDisplayName("自習教室")
    .description("看誰正和你一起讀書，輕點回到教室。")
    .supportedFamilies([.systemSmall, .systemMedium])
    .classroomPushUpdates()
  }
}

enum ClassroomWidgetInk {
  static let paper = Color(red: 0.97, green: 0.95, blue: 0.88)
  static let dark = Color(red: 0.15, green: 0.24, blue: 0.20)
  static let muted = Color(red: 0.30, green: 0.36, blue: 0.31)
  static let wood = Color(red: 0.69, green: 0.51, blue: 0.33)
}

// Small and medium share one roster and the same count: a reserved desk is not an active classmate.
struct ClassroomWidgetView: View {
  @Environment(\.widgetFamily) private var family
  let entry: ClassroomWidgetEntry
  var body: some View { ClassroomWidgetContent(entry: entry, small: family == .systemSmall) }
}

struct ClassroomWidgetContent: View {
  let entry: ClassroomWidgetEntry
  let small: Bool
  private var memberID: UUID? { entry.memberID }
  private var historical: Bool { entry.status == .stale || entry.status == .offline }
  private var desks: [ClassroomWidgetDesk] { entry.roster?.desks ?? [] }
  private var count: Int {
    guard let id = memberID else { return 0 }
    return entry.roster?.studyingPeers(excluding: id) ?? 0
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      Label("自習教室", systemImage: "book.pages.fill")
        .font(.caption.weight(.semibold)).foregroundStyle(ClassroomWidgetInk.muted)
      if entry.status == .idle || entry.status == .closed {
        Spacer(minLength: 1)
        Label(entry.status == .closed ? "教室已關閉" : "還沒加入教室", systemImage: "chair")
          .font(.headline).lineLimit(2).minimumScaleFactor(0.8)
        Text(entry.status == .closed ? "輕點選擇新教室" : "輕點輸入房間碼")
          .font(.caption).foregroundStyle(ClassroomWidgetInk.muted)
        Spacer(minLength: 1)
      } else {
        Text(historical ? "上次在讀 · \(count) 位同學" : "\(count) 位同學在讀書")
          .font(small ? .subheadline.weight(.bold) : .headline.bold()).lineLimit(1).minimumScaleFactor(0.75)
        GeometryReader { bounds in
          let maxVisible = small ? 3 : 6
          let shown = Array(desks.prefix(maxVisible))
          if shown.isEmpty {
            Label("目前沒有座位", systemImage: "chair")
              .font(.caption).foregroundStyle(ClassroomWidgetInk.muted)
              .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
          } else {
            let overflow = desks.count - shown.count
            HStack(spacing: 2) {
              ForEach(shown) { desk in
                WidgetClassmateDesk(desk: desk, mine: desk.id == memberID)
                  .frame(maxWidth: small ? 47 : 55)
              }
              if overflow > 0 {
                Text("+\(overflow)").font(.caption2.bold()).accessibilityLabel("另有 \(overflow) 張桌子")
              }
            }.frame(width: bounds.size.width, height: bounds.size.height, alignment: .leading)
          }
        }
        if let updated = entry.roster?.updatedAt {
          HStack(spacing: 3) {
            if entry.status == .offline { Image(systemName: "wifi.slash") }
            Text(entry.status == .offline ? "離線" : entry.status == .stale ? "上次紀錄" : "更新")
            Text(updated, format: .dateTime.month(.defaultDigits).day().hour().minute())
          }
          .font(.system(size: 10, weight: .medium)).foregroundStyle(ClassroomWidgetInk.muted)
          .lineLimit(1).minimumScaleFactor(0.7)
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    .foregroundStyle(ClassroomWidgetInk.dark)
    .privacySensitive()
    .accessibilityElement(children: .contain)
  }
}

private struct WidgetClassmateDesk: View {
  let desk: ClassroomWidgetDesk
  let mine: Bool

  var body: some View {
    VStack(spacing: 0) {
      ZStack(alignment: .bottom) {
        if desk.isAway {
          VStack { Spacer(minLength: 0); Text("暫離").font(.system(size: 9, weight: .medium)); Spacer(minLength: 1) }
            .foregroundStyle(ClassroomWidgetInk.muted)
        } else {
          ClassroomAvatarView(look: desk.look ?? .init())
            .aspectRatio(1, contentMode: .fit).padding(.bottom, 4)
        }
        VStack(spacing: 0) {
          RoundedRectangle(cornerRadius: 2).fill(ClassroomWidgetInk.wood).frame(height: 5)
          HStack { Rectangle().frame(width: 3); Spacer(); Rectangle().frame(width: 3) }
            .foregroundStyle(ClassroomWidgetInk.wood).padding(.horizontal, 4).frame(height: 5)
        }
      }.frame(maxWidth: 48, maxHeight: 49)
      Text(verbatim: mine ? "你" : desk.name).font(.system(size: 10, weight: .semibold))
        .lineLimit(1).minimumScaleFactor(0.75)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(verbatim: (mine ? "你" : desk.name) + (desk.isAway ? "，暫離" : "，在座")))
  }
}

extension ClassroomWidgetEntry {
  static var example: Self {
    let mine = UUID(), now = Date()
    let desks: [ClassroomWidgetDesk] = [
      .init(id: mine, name: "你", isAway: false, look: .init(fur: "cream", outfit: "scarf")),
      .init(id: UUID(), name: "阿栗", isAway: false, look: .init(fur: "cocoa", outfit: "hoodie")),
      .init(id: UUID(), name: "小米", isAway: true, look: .init(fur: "honey", outfit: "jersey"))
    ]
    return .init(date: now, memberID: mine, roster: .init(generation: UUID(), desks: desks, updatedAt: now), status: .recent)
  }
}
