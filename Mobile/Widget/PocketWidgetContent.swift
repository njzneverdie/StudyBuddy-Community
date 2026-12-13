import AppIntents
import SwiftUI
import WidgetKit

struct RefreshPocketIntent: AppIntent {
  static var title: LocalizedStringResource = "更新吉娃娃近況"
  static var openAppWhenRun: Bool = false

  func perform() async throws -> some IntentResult {
    PocketProvider.recordInteraction()
    _ = await PhoneStore.latestSnapshot()
    WidgetCenter.shared.reloadTimelines(ofKind: PhoneStore.widget)
    return .result()
  }
}

struct ShowPocketBakeIntent: AppIntent {
  static var title: LocalizedStringResource = "回看上次烘焙"
  static var openAppWhenRun: Bool = false
  static var isDiscoverable = false
  @Parameter(title: "烘焙紀錄") var bakeID: String
  @Parameter(title: "中型小工具") var wide: Bool

  init() {}
  init(bakeID: String, wide: Bool) { self.bakeID = bakeID; self.wide = wide }

  func perform() async throws -> some IntentResult {
    PocketProvider.recordInteraction()
    try PhoneStore.showBake(bakeID, wide: wide, at: Date())
    WidgetCenter.shared.reloadTimelines(ofKind: PhoneStore.widget)
    return .result()
  }
}

struct ReturnPocketToLiveIntent: AppIntent {
  static var title: LocalizedStringResource = "回到吉娃娃近況"
  static var openAppWhenRun: Bool = false
  static var isDiscoverable = false

  @Parameter(title: "中型小工具") var wide: Bool
  init() {}
  init(wide: Bool) { self.wide = wide }

  func perform() async throws -> some IntentResult {
    PocketProvider.recordInteraction()
    try PhoneStore.endBakeReplay(wide: wide)
    WidgetCenter.shared.reloadTimelines(ofKind: PhoneStore.widget)
    return .result()
  }
}

struct PocketWidgetContent: View {
  let entry: PocketEntry
  let wide: Bool
  private var lastSync: String {
    guard let pet = entry.pet else { return "到 App 連結桌寵" }
    return "上次同步 " + pet.updatedAt.formatted(.dateTime.month().day().hour().minute())
  }

  @ViewBuilder var body: some View {
    if let usage = entry.pet?.values.usage {
      if wide {
        HStack(spacing: 10) {
          if let bake = entry.pet?.values.lastBake {
            BakeWidgetCard(entry: entry, bake: bake, wide: true, lastSync: lastSync, narrowLayout: true)
          } else {
            standardCard(wide: false)
          }
          Divider()
          PocketUsageView(usage: usage, date: entry.date, compact: false)
        }
      } else {
        VStack(alignment: .leading, spacing: 4) {
          petHeading
          PocketUsageView(usage: usage, date: entry.date, compact: true)
        }
      }
    } else if let bake = entry.pet?.values.lastBake {
      BakeWidgetCard(entry: entry, bake: bake, wide: wide, lastSync: lastSync)
    } else {
      standardCard(wide: wide)
    }
  }

  private var petHeading: some View {
    HStack(spacing: 3) {
      Button(intent: RefreshPocketIntent()) {
        CompanionSceneView(scene: entry.replayScene ?? entry.scene)
          .frame(width: 32, height: 29).contentShape(Rectangle())
      }.accessibilityLabel("更新吉娃娃近況")
      VStack(alignment: .leading, spacing: 0) {
        Text(entry.replayDate == nil ? entry.scene.label : "回看烘焙")
          .font(.system(size: 12, weight: .semibold))
        if let bake = entry.pet?.values.lastBake, entry.replayDate != nil {
          Text(bake.title).font(.system(size: 10))
        } else if let vitality = entry.pet?.values.vitalityPercent {
          Text("體力 \(vitality)%").font(.system(size: 10))
        }
      }.lineLimit(1).minimumScaleFactor(0.75)
      Spacer(minLength: 0)
      if let bake = entry.pet?.values.lastBake {
        if entry.replayDate != nil {
          Button(intent: ReturnPocketToLiveIntent(wide: wide)) {
            Image(systemName: "arrow.uturn.backward").padding(3)
          }.accessibilityLabel("回到近況")
        } else {
          Button(intent: ShowPocketBakeIntent(bakeID: bake.widgetID, wide: wide)) {
            Image(systemName: "clock.arrow.circlepath").padding(3)
          }.accessibilityLabel("回看上次烘焙，" + bake.title)
        }
      }
    }.buttonStyle(.plain).foregroundStyle(Color(red: 0.12, green: 0.22, blue: 0.17))
  }

  private func standardCard(wide: Bool) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack(spacing: 4) {
        Text(entry.scene.label).font(.headline).lineLimit(1).minimumScaleFactor(0.75)
        Spacer(minLength: 2)
        Button(intent: RefreshPocketIntent()) {
          Image(systemName: "arrow.clockwise").font(.caption.weight(.semibold))
            .padding(4).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("更新吉娃娃近況")
      }
      if wide {
        HStack(spacing: 10) {
          CompanionSceneView(scene: entry.scene)
          VStack(alignment: .leading, spacing: 3) {
            if let detail = entry.scene.detail { Text(detail).font(.caption.weight(.semibold)) }
            if let pet = entry.pet {
              Text("肌肉 Lv. \(pet.values.stage)").font(.subheadline.weight(.semibold))
              if let vitality = pet.values.vitalityPercent { Text("體力 \(vitality)%").font(.caption) }
              Text("陪練 \(pet.values.sets) 組").font(.caption)
              if let week = pet.values.week {
                Text("本週 \(week.minutes) 分 · \(week.tasks) 項").font(.caption2).lineLimit(1)
              }
            }
            if entry.watching {
              Text(entry.threshold.map { Calendar.current.isDate($0, inSameDayAs: entry.date) } == true
                   ? "今日已達門檻" : "已設定使用觀察").font(.caption2)
            }
          }.fixedSize(horizontal: true, vertical: false)
        }
      } else {
        CompanionSceneView(scene: entry.scene)
        if let pet = entry.pet {
          HStack {
            Text("Lv. \(pet.values.stage)")
            Spacer()
            if let vitality = pet.values.vitalityPercent { Text("體力 \(vitality)%") }
            else { Text("陪練 \(pet.values.sets) 組") }
          }.font(.caption.weight(.semibold))
        }
      }
      Text(lastSync).font(.caption2).lineLimit(1).minimumScaleFactor(0.72)
        .foregroundStyle(.secondary)
    }.foregroundStyle(Color(red: 0.12, green: 0.22, blue: 0.17))
  }
}

private struct BakeWidgetCard: View {
  let entry: PocketEntry
  let bake: CompanionSnapshot.BakeMemory
  let wide: Bool
  let lastSync: String
  var narrowLayout = false
  private var replaying: Bool { entry.replayDate != nil }

  private var compactStatus: String {
    entry.scene.label == "等候 Mac 更新" ? "等候同步" : entry.scene.label
  }

  var body: some View {
    if wide && !narrowLayout { regularCard } else { compactCard }
  }

  private var compactCard: some View {
    VStack(alignment: .leading, spacing: 0) {
      if replaying {
        Text("回看烘焙").font(.system(size: 10, weight: .semibold))
        Text(bake.title).font(.subheadline.bold()).lineLimit(2).minimumScaleFactor(0.75)
        HStack(spacing: 2) {
          CompanionSceneView(scene: entry.replayScene ?? entry.scene)
          Button(intent: ReturnPocketToLiveIntent(wide: wide)) {
            VStack(spacing: 0) {
              if entry.scene.frame != nil {
                CompanionSceneView(scene: entry.scene).frame(width: 30, height: 24)
              } else {
                Image(systemName: "arrow.uturn.backward")
              }
              Text("回近況").font(.system(size: 10, weight: .semibold))
            }.frame(width: 44, height: 44)
              .background(Color.primary.opacity(0.075), in: RoundedRectangle(cornerRadius: 11))
              .contentShape(Rectangle())
          }.accessibilityLabel("回到近況")
        }
        Text("近況：" + compactStatus).font(.system(size: 10, weight: .semibold))
          .lineLimit(1).minimumScaleFactor(0.72)
      } else {
        HStack(spacing: 2) {
          VStack(alignment: .leading, spacing: 1) {
            Text(compactStatus).font(.caption.weight(.semibold)).lineLimit(2).minimumScaleFactor(0.75)
            if let vitality = entry.pet?.values.vitalityPercent {
              Text("體力 \(vitality)%").font(.system(size: 10, weight: .medium))
                .lineLimit(1).minimumScaleFactor(0.75)
            }
          }.frame(maxWidth: .infinity, alignment: .leading)
          Button(intent: RefreshPocketIntent()) {
            Image(systemName: "arrow.clockwise").frame(width: 44, height: 44).contentShape(Rectangle())
          }.accessibilityLabel("更新吉娃娃近況")
        }
        HStack(spacing: 2) {
          CompanionSceneView(scene: entry.scene)
          Button(intent: ShowPocketBakeIntent(bakeID: bake.widgetID, wide: wide)) {
            control("clock.arrow.circlepath", label: "回看烘焙")
          }.accessibilityLabel("回看上次烘焙，" + bake.title)
        }
      }
      Text(lastSync).font(.system(size: 9)).lineLimit(1).minimumScaleFactor(0.72)
    }.buttonStyle(.plain).foregroundStyle(Color(red: 0.12, green: 0.22, blue: 0.17))
  }

  private var regularCard: some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack(alignment: .center, spacing: wide ? 10 : 2) {
        VStack(alignment: .leading, spacing: 1) {
          if replaying {
            Label("回看烘焙", systemImage: "clock.arrow.circlepath")
              .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
          }
          Text(replaying ? bake.title : entry.scene.label)
            .font(.headline).lineLimit(replaying ? 2 : 1).minimumScaleFactor(0.75)
          CompanionSceneView(scene: entry.replayScene ?? entry.scene)
        }
        if wide, let pet = entry.pet {
          VStack(alignment: .leading, spacing: 3) {
            if replaying {
              Text("烘焙時間").font(.caption2).foregroundStyle(.secondary)
              Text(bake.frame.endsAt.formatted(.dateTime.month().day().hour().minute())).font(.caption)
              Divider().frame(width: 55)
              Text("近況：").font(.caption2).foregroundStyle(.secondary)
              Text(entry.scene.label).font(.caption.weight(.semibold)).lineLimit(2)
            } else {
              if let detail = entry.scene.detail { Text(detail).font(.caption.weight(.semibold)) }
              Text("肌肉 Lv. \(pet.values.stage)").font(.subheadline.weight(.semibold))
              if let vitality = pet.values.vitalityPercent { Text("體力 \(vitality)%").font(.caption) }
              Text("陪練 \(pet.values.sets) 組").font(.caption)
              if let week = pet.values.week {
                Text("本週 \(week.minutes) 分 · \(week.tasks) 項").font(.caption2).lineLimit(1)
              }
              if entry.watching {
                Text(entry.threshold.map { Calendar.current.isDate($0, inSameDayAs: entry.date) } == true
                     ? "今日已達門檻" : "已設定使用觀察").font(.caption2)
              }
            }
          }.frame(maxWidth: wide ? 114 : nil, alignment: .leading)
        }
        VStack(spacing: 0) {
          if replaying {
            Button(intent: ReturnPocketToLiveIntent(wide: wide)) {
              control("arrow.uturn.backward", label: "近況")
            }.accessibilityLabel("回到近況")
            if entry.scene.frame != nil {
              CompanionSceneView(scene: entry.scene).frame(width: 42, height: 36)
                .accessibilityLabel("近況：" + entry.scene.label)
            }
          } else {
            Button(intent: ShowPocketBakeIntent(bakeID: bake.widgetID, wide: wide)) {
              control("clock.arrow.circlepath", label: "回看烘焙")
            }.accessibilityLabel("回看上次烘焙，" + bake.title)
            Button(intent: RefreshPocketIntent()) {
              Image(systemName: "arrow.clockwise").frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel("更新吉娃娃近況")
          }
        }.font(.caption.weight(.semibold)).buttonStyle(.plain)
      }
      Text(lastSync).font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.72)
    }.foregroundStyle(Color(red: 0.12, green: 0.22, blue: 0.17))
  }

  private func control(_ symbol: String, label: String) -> some View {
    VStack(spacing: 2) {
      Image(systemName: symbol).font(.system(size: 13, weight: .semibold))
      Text(label).font(.caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
    }
    .frame(width: 44, height: 44)
    .background(Color.primary.opacity(0.075), in: RoundedRectangle(cornerRadius: 11))
    .contentShape(Rectangle())
  }
}

struct PocketUsageView: View {
  let usage: CompanionUsage
  let date: Date
  let compact: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: compact ? 2 : 5) {
      ForEach(CompanionUsage.Kind.allCases, id: \.self) { kind in
        let window = usage.window(for: kind, at: date)
        let sampled = usage.checkedAt(for: kind)
        let historical = sampled.map { date.timeIntervalSince($0) >= PocketUsageTimeline.freshness } == true
        let current = window?.isCurrent(at: date) == true
        let title = name(kind, window: window)
        VStack(alignment: .leading, spacing: 0) {
          HStack(spacing: 2) {
            Text(verbatim: title)
            Spacer(minLength: 1)
            if let window, current {
              let remaining = window.remainingPercent.formatted(.number.precision(.fractionLength(0...1)))
              Text(verbatim: (historical ? "上次餘 " : "餘 ") + remaining + "%").monospacedDigit()
            } else {
              Text(window == nil ? "無資料" : "待更新")
            }
          }
          .font(.system(size: compact ? 11 : 13, weight: .semibold))
          HStack(spacing: 2) {
            if let reset = window?.resetsAt {
              Text("重設 " + stamp(reset))
            } else if current {
              Text("重設時間未提供")
            } else {
              Text("等候 Mac 用量")
            }
          }
          .font(.system(size: compact ? 10 : 11)).foregroundStyle(Color(red: 0.29, green: 0.36, blue: 0.31))
        }
        .lineLimit(1).minimumScaleFactor(0.78)
        .accessibilityElement(children: .combine)
        .accessibilityHint(sampled.map { "上次查詢 " + stamp($0) } ?? "")
      }
    }
    .foregroundStyle(Color(red: 0.12, green: 0.22, blue: 0.17))
    .frame(maxWidth: .infinity, alignment: .leading)
    .privacySensitive()
  }

  private func name(_ kind: CompanionUsage.Kind, window: CompanionUsage.Window?) -> String {
    switch kind {
    case .chatGPT:
      guard let window else { return "ChatGPT" }
      let period = window.title == "5 小時" ? "5h" : window.title
      return "ChatGPT " + period
    case .claudeFiveHour: return "Claude 5h"
    case .claudeWeek: return "Claude 每週"
    }
  }

  // Fixed-width, local 24-hour time fits even when a reset crosses midnight.
  private func stamp(_ time: Date) -> String {
    let parts = Calendar.current.dateComponents([.month, .day, .hour, .minute], from: time)
    return String(format: "%d/%d %02d:%02d", parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0, parts.minute ?? 0)
  }
}
