import AppKit
import SwiftUI

@MainActor
final class UsagePanel {
  private let dashboard: UsageDashboard
  private var window: NSWindow?
  var isVisible: Bool { window?.isVisible == true && window?.isMiniaturized == false }

  init(dashboard: UsageDashboard) { self.dashboard = dashboard }

  func show(config: Config) {
    if window == nil {
      let view = UsagePanelView(dashboard: dashboard)
      let panel = NSWindow(contentViewController: NSHostingController(rootView: view))
      panel.title = "AI 用量"
      panel.styleMask = [.titled, .closable, .resizable, .miniaturizable]
      panel.isReleasedWhenClosed = false
      panel.setContentSize(NSSize(width: config.appearance.settingsWidth, height: config.appearance.settingsHeight))
      panel.center()
      window = panel
    }
    NSApp.activate(ignoringOtherApps: true)
    window?.deminiaturize(nil)
    window?.makeKeyAndOrderFront(nil)
    dashboard.refreshIfDue(interval: config.usageRefreshSeconds)
  }
}

struct PetUsageSummary: View {
  @ObservedObject var dashboard: UsageDashboard

  var body: some View {
    let usage = dashboard.companionUsage
    let now = Date()
    let resets = (usage.chatGPT + usage.claude).compactMap(\.resetsAt).filter { $0 > now }
    TimelineView(.explicit([now] + resets.sorted())) { context in
      VStack(alignment: .leading, spacing: 6) {
        ForEach(CompanionUsage.Kind.allCases, id: \.self) { kind in
          let window = usage.window(for: kind, at: context.date)
          VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
              Text(title(kind, window)).font(.caption.bold())
              Spacer()
              if let window, window.isCurrent(at: context.date) {
                Text("已用 \(percent(window.usedPercent))%").foregroundStyle(.secondary)
                Text("剩餘 \(percent(window.remainingPercent))%").fontWeight(.semibold)
              } else if window != nil { Text("已重設，待更新") }
              else if usage.checkedAt(for: kind) == nil { Text("讀取中…") }
              else { Text("暫無資料") }
            }
            if let window, window.isCurrent(at: context.date) {
              HStack {
                ProgressView(value: window.remainingPercent, total: 100)
                  .controlSize(.small).accessibilityHidden(true)
                if let reset = window.resetsAt {
                  Text("重設 \(reset.formatted(.dateTime.month(.defaultDigits).day().hour().minute()))")
                    .fixedSize(horizontal: true, vertical: false)
                } else { Text("重設時間未知") }
              }.font(.caption2).foregroundStyle(.secondary)
            }
          }
          .accessibilityElement(children: .combine)
        }
      }.font(.caption).monospacedDigit()
    }
  }

  private func title(_ kind: CompanionUsage.Kind, _ window: CompanionUsage.Window?) -> String {
    switch kind {
    case .chatGPT: window.map { "ChatGPT · " + $0.title } ?? "ChatGPT"
    case .claudeFiveHour: "Claude · 5 小時"
    case .claudeWeek: "Claude · 每週"
    }
  }

  private func percent(_ value: Double) -> String {
    value.formatted(.number.precision(.fractionLength(0...1)))
  }
}

private struct UsagePanelView: View {
  @ObservedObject var dashboard: UsageDashboard

  var body: some View {
    VStack(alignment: .leading) {
      HStack {
        Text("訂閱剩餘額度").font(.title2.bold())
        Spacer()
        Button(action: dashboard.refresh) {
          Label(dashboard.isRefreshing ? "更新中" : "重新整理", systemImage: "arrow.clockwise")
        }
        .disabled(dashboard.isRefreshing)
        .keyboardShortcut("r")
      }
      Divider()
      ScrollView {
        VStack(alignment: .leading) {
          ForEach(UsageProvider.allCases, id: \.self) { provider in
            GroupBox {
              VStack(alignment: .leading) {
                switch dashboard.readings[provider] ?? .loading {
                case .loading:
                  Text("正在讀取用量…").foregroundStyle(.secondary)
                case .unavailable(let message):
                  Text(message).foregroundStyle(.secondary).textSelection(.enabled)
                case .available(let windows, let updated):
                  TimelineView(.everyMinute) { context in
                    VStack(alignment: .leading) {
                      ForEach(windows.indices, id: \.self) { index in
                        if index != windows.startIndex { Divider() }
                        row(windows[index], at: context.date)
                      }
                    }
                  }
                  Text("最近查詢 \(updated.formatted(date: .omitted, time: .standard))")
                    .font(.caption).foregroundStyle(.secondary)
                }
                Link("查看官方用量", destination: provider.officialURL).font(.callout)
              }
              .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical)
            } label: {
              Text(provider.title).font(.headline)
            }
          }
        }
      }
    }
    .padding()
  }

  @ViewBuilder private func row(_ window: UsageWindow, at date: Date) -> some View {
    if window.isCurrent(at: date) {
      let remaining = window.remainingPercent.formatted(.number.precision(.fractionLength(0...1)))
      let used = window.usedPercent.formatted(.number.precision(.fractionLength(0...1)))
      HStack(alignment: .firstTextBaseline) {
        Text(window.title)
        Spacer()
        Text("剩餘 \(remaining)%").font(.headline).monospacedDigit()
      }
      ProgressView(value: window.remainingPercent, total: 100).accessibilityHidden(true)
      Text("已用 \(used)%").font(.caption).foregroundStyle(.secondary)
      if let reset = window.resetsAt {
        Text("重設於 \(reset.formatted(date: .abbreviated, time: .shortened))")
          .font(.caption).foregroundStyle(.secondary)
      }
    } else {
      Text(window.title)
      Text("已到重設時間，等待最新額度。").font(.callout).foregroundStyle(.secondary)
    }
  }
}
