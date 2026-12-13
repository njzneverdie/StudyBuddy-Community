#if !STUDYBUDDY_PERSONAL
import DeviceActivity
import FamilyControls
import SwiftUI
import WidgetKit

struct ScreenTimeSettings: View {
  @Environment(\.scenePhase) private var scene
  @State private var choosingApps = false
  @State private var selection = (PhoneStore.defaults.data(forKey: "selection").flatMap {
    try? JSONDecoder().decode(FamilyActivitySelection.self, from: $0)
  }) ?? FamilyActivitySelection()
  @State private var minutes = PhoneStore.minutes
  @State private var monitoring = PhoneStore.defaults.bool(forKey: "monitoring")
  @State private var message = ""
  @State private var lastHit = PhoneStore.hit
  private let monitorName = DeviceActivityName("StudyBuddy.daily")
  private var count: Int {
    selection.applicationTokens.count + selection.categoryTokens.count + selection.webDomainTokens.count
  }

  var body: some View {
    Section("自己想留意的 App") {
      Button("授權並選擇 App") {
        Task { @MainActor in
          do {
            try await AuthorizationCenter.shared.requestAuthorization(for: .individual)
            choosingApps = true
          } catch { message = error.localizedDescription }
        }
      }
      Picker("每日合計使用門檻", selection: $minutes) {
        ForEach(PhoneRules.shared.thresholds, id: \.self) { Text("\($0) 分鐘").tag($0) }
      }
      Text("已選 \(count) 個項目。達到門檻時，小工具會記下時間。").font(.caption)
      Button(monitoring ? "套用目前選擇" : "啟用每日觀察") { begin() }.disabled(count == 0)
      if monitoring { Button("停止觀察") { stop() } }
      if let hit = lastHit, Calendar.current.isDateInToday(hit) {
        Text("上次達標 " + hit.formatted(date: .omitted, time: .shortened))
      }
      if !message.isEmpty { Text(message).font(.caption) }
    }
    .familyActivityPicker(isPresented: $choosingApps, selection: $selection)
    .onAppear { reconcile() }
    .onChange(of: scene) { _, phase in if phase == .active { reconcile() } }
  }
  private func reconcile() {
    lastHit = PhoneStore.hit
    monitoring = DeviceActivityCenter().activities.contains(monitorName) && AuthorizationCenter.shared.authorizationStatus == .approved
    if PhoneStore.defaults.bool(forKey: "monitoring") != monitoring {
      PhoneStore.defaults.set(monitoring, forKey: "monitoring")
      if !monitoring { PhoneStore.defaults.removeObject(forKey: "hit"); lastHit = nil }
      WidgetCenter.shared.reloadTimelines(ofKind: PhoneStore.widget)
    }
  }
  private func begin() {
    guard AuthorizationCenter.shared.authorizationStatus == .approved, count > 0 else {
      message = "請先授權並選擇要觀察的 App。"; return
    }
    do {
      let data = try JSONEncoder().encode(selection)
      let schedule = DeviceActivitySchedule(intervalStart: .init(hour: 0, minute: 0),
                                           intervalEnd: .init(hour: 23, minute: 59, second: 59), repeats: true)
      let event: DeviceActivityEvent
      if #available(iOS 17.4, *) {
        event = DeviceActivityEvent(applications: selection.applicationTokens, categories: selection.categoryTokens,
                                    webDomains: selection.webDomainTokens, threshold: .init(minute: minutes), includesPastActivity: false)
      } else {
        event = DeviceActivityEvent(applications: selection.applicationTokens, categories: selection.categoryTokens,
                                     webDomains: selection.webDomainTokens, threshold: .init(minute: minutes))
      }
      try DeviceActivityCenter().startMonitoring(monitorName, during: schedule, events: [.init("threshold"): event])
      PhoneStore.defaults.set(data, forKey: "selection")
      PhoneStore.defaults.set(minutes, forKey: "minutes")
      PhoneStore.defaults.removeObject(forKey: "hit")
      lastHit = nil
      monitoring = true
      PhoneStore.defaults.set(true, forKey: "monitoring")
      WidgetCenter.shared.reloadTimelines(ofKind: PhoneStore.widget)
      message = "已套用，將觀察所選項目的合計使用時間。"
    } catch { message = error.localizedDescription; reconcile() }
  }
  private func stop() {
    DeviceActivityCenter().stopMonitoring([monitorName])
    monitoring = false
    PhoneStore.defaults.set(false, forKey: "monitoring")
    PhoneStore.defaults.removeObject(forKey: "hit")
    lastHit = nil
    WidgetCenter.shared.reloadTimelines(ofKind: PhoneStore.widget)
    message = "已停止。"
  }
}
#endif
