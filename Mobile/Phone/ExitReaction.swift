import AppIntents
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import WidgetKit

struct LeaveDistractingApp: AppIntent {
  static let title: LocalizedStringResource = "離開分心 App，更新吉娃娃表情"
  static let description = IntentDescription("讓桌面小工具的吉娃娃生氣，稍後恢復精神。可用在 App 已關閉的個人自動化。")
  static let openAppWhenRun = false
  func perform() async throws -> some IntentResult {
    try await ExitReactionStore.shared.record()
    return .result()
  }
}

actor ExitReactionStore {
  static let shared = ExitReactionStore()
  static let folderKey = "reactionFolderBookmark"
  private let defaults = UserDefaults.standard
  private var bookmark: Data? { defaults.data(forKey: Self.folderKey) }
  static var usbExportFile: URL {
    URL.applicationSupportDirectory
      .appendingPathComponent(PhoneRules.shared.usbExportDirectory, isDirectory: true)
      .appendingPathComponent(PhoneRules.shared.reactionFilename)
  }

  func record() throws {
    let rules = PhoneRules.shared
    let event = PhoneReaction(at: Date(), angrySeconds: rules.angrySeconds, tiredSeconds: rules.tiredSeconds)
    try PhoneStore.put(JSONEncoder().encode(event), for: "exitReaction")
    WidgetCenter.shared.reloadTimelines(ofKind: PhoneStore.widget)
    // A temporary iCloud failure must not turn a successful local shortcut into a notification.
    // The latest event is durable; the app retries this optional delivery when foregrounded.
    try? publish(event)
  }

  func connect(_ url: URL) throws {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    let data = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
    let event = PhoneStore.reaction ?? PhoneReaction(at: Date(), angrySeconds: 0, tiredSeconds: 0)
    try write(event, in: url)
    defaults.set(data, forKey: Self.folderKey)
    if let latest = PhoneStore.reaction { try? exportForUSB(latest) }
  }

  func disconnect() {
    defaults.removeObject(forKey: Self.folderKey)
    try? FileManager.default.removeItem(at: Self.usbExportFile)
  }

  func retry() throws {
    if let event = PhoneStore.reaction { try publish(event) }
  }
  private func publish(_ event: PhoneReaction) throws {
    guard let bookmark else { return }
    // Each transport can deliver the same event independently.
    try? exportForUSB(event)
    var stale = false
    let url = try URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    try write(event, in: url)
    if stale {
      defaults.set(try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil), forKey: Self.folderKey)
    }
  }
  private func exportForUSB(_ event: PhoneReaction) throws {
    let file = Self.usbExportFile
    var folder = file.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try folder.setResourceValues(values)
    let data = try JSONEncoder().encode(event)
    try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }
  private func write(_ event: PhoneReaction, in folder: URL) throws {
    let file = folder.appendingPathComponent(PhoneRules.shared.reactionFilename)
    var coordinationError: NSError?
    var result: Result<Void, Error>?
    NSFileCoordinator().coordinate(writingItemAt: file, options: .forMerging, error: &coordinationError) { target in
      result = Result {
        if FileManager.default.fileExists(atPath: target.path) {
          let old = try PhoneReaction.read(target)
          if old.id == event.id || old.occurred > event.occurred { return }
        }
        try JSONEncoder().encode(event).write(to: target, options: .atomic)
      }
    }
    if let coordinationError { throw coordinationError }
    guard let result else { throw CocoaError(.fileWriteUnknown) }
    try result.get()
  }
}

struct ExitReactionSettings: View {
  @State private var lastReaction: Date?
  @State private var picking = false
  @State private var linked = UserDefaults.standard.data(forKey: ExitReactionStore.folderKey) != nil
  @State private var issue: String?
  @Environment(\.scenePhase) private var scene
  var body: some View {
    Section("離開分心 App 時") {
      Text("長按 iPhone 主畫面，加入 StudyBuddy 的「吉娃娃的近況」小工具。")
      if #available(iOS 27, *) {
        Text("在「捷徑」加入「離開分心 App，更新吉娃娃表情」，於「編輯」設定 App 關閉時觸發，再到「自動化」開啟這條捷徑。")
      } else {
        Text("在「捷徑 → 自動化 → App」選 Instagram、YouTube 或其他 App，勾「已關閉」與「立即執行」，加入「離開分心 App，更新吉娃娃表情」。")
      }
      Text("回到主畫面後可在 Widget 看牠從生氣變沒精神，再恢復原樣。").font(.caption)
      if let lastReaction {
        Text("最近一次收到捷徑：" + lastReaction.formatted(date: .abbreviated, time: .standard)).font(.caption)
      }
      Button(linked ? "更換情緒分享資料夾" : "分享表情到 Mac…") { picking = true }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
          Task { @MainActor in
            do { try await ExitReactionStore.shared.connect(result.get()); linked = true; issue = nil }
            catch { if (error as NSError).code != NSUserCancelledError { issue = error.localizedDescription } }
          }
        }
      if linked {
        Text("在 Mac 的「iPhone 小工具」選取同一份 " + PhoneRules.shared.reactionFilename + "。").font(.caption)
        Button("停止分享表情") { Task { await ExitReactionStore.shared.disconnect(); linked = false; issue = nil } }
      }
      if let issue { Text(issue).font(.caption).foregroundStyle(.secondary) }
    }
    .onAppear { lastReaction = PhoneStore.reaction?.occurred }
    .onChange(of: scene) { _, phase in
      if phase == .active { lastReaction = PhoneStore.reaction?.occurred }
    }
    .task(id: scene == .active && linked) {
      guard linked && scene == .active else { return }
      do { try await ExitReactionStore.shared.retry(); issue = nil }
      catch { issue = "表情已存在手機。請確認 iCloud 資料夾可用；若同名檔案格式有誤，可更換分享資料夾。" }
    }
  }
}
