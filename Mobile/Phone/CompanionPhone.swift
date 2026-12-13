import SwiftUI
import UniformTypeIdentifiers
import WidgetKit

@main struct CompanionPhone: App {
  @UIApplicationDelegateAdaptor(PhotoBackgroundDelegate.self) private var photoBackgroundDelegate
  @Environment(\.scenePhase) private var phase
  var body: some Scene {
    WindowGroup { PhoneHome() }
      .onChange(of: phase) { _, phase in
        if phase == .background { PhotoBackgroundDelegate.schedule() }
      }
  }
}

enum PhoneDestination: Hashable { case classroom }

struct PhoneHome: View {
  @State private var destinations: [PhoneDestination] = []
  @Environment(\.scenePhase) private var scene
  @StateObject private var classroom = ClassroomPhoneClient()
  @ObservedObject private var nearby = NearbySceneCentral.shared
  @State private var snapshot = PhoneStore.snapshot
  @State private var pickingFile = false
  @State private var fileMessage = ""
  @State private var readRequest = UUID()
  @State private var readingFile = false
  @State private var linked = PhoneStore.sceneLinked
  @State private var usingUSB = PhoneStore.usesUSB
  var body: some View {
    NavigationStack(path: $destinations) {
      List {
        ClassroomPhoneLink(client: classroom)
        Section {
          if nearby.enabled {
            Label("附近的 Mac 同步已啟用", systemImage: "antenna.radiowaves.left.and.right")
            Button("關閉附近同步") { nearby.disable(); snapshot = PhoneStore.snapshot }
          } else {
            Button(linked && !usingUSB ? "從狀態檔改用附近的 Mac" : "連接附近的 Mac") {
              nearby.enable(switchingSource: !usingUSB)
              if nearby.enabled {
                readRequest = UUID()
                readingFile = false
                linked = PhoneStore.sceneLinked
                usingUSB = PhoneStore.usesUSB
                snapshot = PhoneStore.snapshot
              }
            }
          }
          if !nearby.status.isEmpty { Text(nearby.status).font(.caption) }
        } header: {
          Text("附近同步")
        } footer: {
          Text("先用傳輸線與 Mac 配對，再允許 StudyBuddy 使用藍牙。之後在 Mac 附近，手機會自動收到吉娃娃的活動。小工具的顯示時間由 iOS 安排。")
        }
        PhotoTransferSettings()
        FamilyPhotoInviteSection()
        ExitReactionSettings()
        Section("Mac 上的吉娃娃") {
          TimelineView(.animation(minimumInterval: 1, paused: scene != .active)) { context in
            let scene = CompanionScene(snapshot: snapshot, date: context.date,
                                       face: PhoneStore.reaction?.face(at: context.date) ?? .calm)
            HStack(spacing: 12) {
              CompanionSceneView(scene: scene).frame(width: 112, height: 102)
              VStack(alignment: .leading, spacing: 3) {
                Text(scene.label).font(.headline)
                if let detail = scene.detail { Text(detail).font(.caption) }
                if let end = scene.frame?.endsAt, scene.action == scene.frame?.action {
                  Text("此畫面至 " + end.formatted(date: .omitted, time: .shortened)).font(.caption2)
                    .foregroundStyle(.secondary)
                }
              }
            }
          }
          HStack {
            if let s = snapshot {
              VStack(alignment: .leading) {
                Text("肌肉 Lv. \(s.values.stage) · 健身 \(s.values.sets) 組")
                Text("飽足 \(s.values.food)% · 心情 \(s.values.mood)%").font(.subheadline)
                if let vitality = s.values.vitalityPercent {
                  Text("體力 \(vitality)%").font(.subheadline)
                }
                Text("收成 \(s.values.harvest) 份").font(.caption)
              }
            } else { Text("從 Mac 的腳印選單開啟「iPhone 小工具」，再連結同一份狀態檔。") }
          }
          if let s = snapshot {
            Text("Mac 更新於 " + s.updatedAt.formatted()).font(.caption)
            Text("畫面開啟時每 " + String(PhoneRules.shared.foregroundRefreshSeconds) + " 秒檢查更新。")
              .font(.caption).foregroundStyle(.secondary)
          }
          Button("選擇 Mac 狀態檔") { pickingFile = true }
          if !usingUSB || !linked {
            Button("接收已配對 Mac 的 USB 狀態") {
              do { try PhoneStore.selectUSB(true); readRequest = UUID(); readingFile = false; linked = true; usingUSB = true; refreshFile() }
              catch { fileMessage = error.localizedDescription }
            }
          }
          if linked {
            Button("重新讀取") { refreshFile() }
            Button("解除狀態檔") {
              do { try PhoneStore.selectUSB(false) }
              catch { fileMessage = error.localizedDescription; return }
              if nearby.enabled { nearby.disable() }
              readRequest = UUID()
              readingFile = false
              linked = false
              usingUSB = false
              snapshot = nil
              fileMessage = ""
            }
          }
          if !fileMessage.isEmpty { Text(fileMessage).font(.caption) }
        }
        if let week = snapshot?.values.week {
          Section("Mac 週回顧 · " + week.startsOn + " 起") {
            Label("陪讀 " + String(week.minutes) + " 分鐘", systemImage: "book")
            Label("完成 " + String(week.tasks) + " 項待辦", systemImage: "checkmark.circle")
            Text("健身 " + String(week.sets) + " 組 · 收成 " + String(week.harvests) + " 份")
          }
        }
        #if !STUDYBUDDY_PERSONAL
        ScreenTimeSettings()
        #endif
      }.navigationTitle("StudyBuddy")
        .navigationDestination(for: PhoneDestination.self) { _ in ClassroomPhoneView(client: classroom) }
    }
      .onOpenURL { url in
        guard let route = ClassroomWidgetRoute(url) else { return }
        classroom.receiveInvitation(route.code)
        destinations = [.classroom]
      }
      .onChange(of: scene, initial: true) { _, phase in classroom.setForeground(phase == .active) }
      .onChange(of: nearby.receivedAt) { _, _ in snapshot = PhoneStore.snapshot }
      .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.json]) { result in
        do { selectFile(try result.get()) }
        catch { if (error as NSError).code != NSUserCancelledError { fileMessage = error.localizedDescription } }
      }
      .task(id: scene == .active && linked) {
        do { try PhoneStore.migrateSceneLink() } catch { fileMessage = error.localizedDescription }
        usingUSB = PhoneStore.usesUSB
        if scene == .active { nearby.resume() }
        guard scene == .active && linked else { return }
        while !Task.isCancelled {
          if !readingFile { refreshFile() }
          do { try await Task.sleep(for: .seconds(PhoneRules.shared.foregroundRefreshSeconds)) }
          catch { return }
        }
      }
  }
  private func selectFile(_ url: URL) {
    let request = UUID()
    readRequest = request
    readingFile = true
    Task { @MainActor in
      defer { if request == readRequest { readingFile = false } }
      do {
        try await PhoneStore.selectFile(url)
        guard request == readRequest else { return }
        linked = PhoneStore.sceneLinked
        usingUSB = PhoneStore.usesUSB
        if !usingUSB && nearby.enabled { nearby.disable() }
        snapshot = PhoneStore.snapshot
        fileMessage = ""
      } catch { if request == readRequest { fileMessage = "無法讀取，請確認狀態檔已下載。" } }
    }
  }

  private func refreshFile() {
    let request = UUID()
    readRequest = request
    readingFile = true
    Task { @MainActor in
      defer { if request == readRequest { readingFile = false } }
      do {
        let result = try await PhoneStore.refreshScene()
        guard request == readRequest else { return }
        if result != snapshot { snapshot = result }
        fileMessage = ""
      } catch {
        guard request == readRequest else { return }
        snapshot = PhoneStore.snapshot
        if nearby.enabled && snapshot != nil { fileMessage = ""; return }
        fileMessage = PhoneStore.usesUSB ? "等候已配對的 Mac 傳來狀態。"
          : "無法讀取，請確認已下載 Mac 匯出的桌寵狀態檔。"
      }
    }
  }
}
