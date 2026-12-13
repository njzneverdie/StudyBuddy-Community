import AppKit
import CryptoKit
import Darwin
import EventKit
import UniformTypeIdentifiers

struct MuseExport {
  let data: Data
  let modified: Date?
  let plan: MusePlan?

  init(url: URL, matching cached: Data?) throws {
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    data = try file.read(upToCount: 1_000_001) ?? Data()
    plan = data == cached ? nil : try MusePlan.read(data)
    var info = stat()
    if fstat(file.fileDescriptor, &info) == 0 {
      modified = Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000)
    } else { modified = nil }
  }
}

struct MuseReceipt: Codable {
  let path, list, digest: String
  let checked: Date
  let total, updated: Int
  static let key = "StudyBuddy.museReceipt"

  static func load() -> Self? {
    UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
  }
}

extension RemindersService {
  enum MuseRead { case once, connect, follow }

  func configureMuseTimer() {
    museTimer?.invalidate()
    museTimer = nil
    guard let binding = museFile else { return }
    if !ready, EKEventStore.authorizationStatus(for: .reminder) != .fullAccess,
       isMirrorBinding(binding), let path = binding["path"] {
      restoreMirror(path: path)
    }
    DispatchQueue.main.async { [weak self] in self?.pollMuse() }
    museTimer = Timer.scheduledTimer(withTimeInterval: b.c.musePollSeconds, repeats:true) { [weak self] _ in self?.pollMuse() }
  }
  func stopMuse() {
    museFile = nil
    museExportDate = nil
    lastMuseData = nil
    lastMirrorData = nil
    museItems = []
    if b.state.museCountSource != nil {
      b.state.counts = [:]
      b.state.museCountSource = nil
      b.persist()
    }
    if b.state.lastMuseList != nil {
      b.state.lastMuseList = nil
      b.persist()
    }
    museReceipt = nil
    UserDefaults.standard.removeObject(forKey: MuseReceipt.key)
    UserDefaults.standard.removeObject(forKey:"StudyBuddy.musePlan")
    configureMuseTimer()
    museStatus = "已停止追蹤。"
  }
  func pollMuse() {
    guard !importingPlan, let file = museFile, let path = file["path"] else { return }
    if !ready {
      guard EKEventStore.authorizationStatus(for: .reminder) != .fullAccess,
            isMirrorBinding(file) else { return }
      readMirror(URL(fileURLWithPath: path), binding: file)
      return
    }
    guard let target = selected else { return }
    if file["list"] == "", file["name"] == target.title {
      var resolved = file
      resolved["list"] = target.calendarIdentifier
      museFile = resolved
      UserDefaults.standard.set(resolved, forKey: "StudyBuddy.musePlan")
    }
    guard target.calendarIdentifier == museFile?["list"] else {
      if museStatus != "目前使用其他提醒事項清單，檔案更新已暫停。" { museStatus = "目前使用其他提醒事項清單，檔案更新已暫停。" }
      return
    }
    readMuse(URL(fileURLWithPath:path), target:target, mode:.follow)
  }
  private func isMirrorBinding(_ binding: [String: String]) -> Bool {
    binding["list"] == b.c.listID || (binding["list"] == "" && binding["name"] == b.c.listName)
  }
  func visiblePlan(_ plan: MusePlan, path: String, list: String?) -> MusePlan {
    let removed = removedMuseIDs(path: path, list: list)
    return MusePlan(format: plan.format, tasks: plan.tasks.filter { !removed.contains($0.id) })
  }

  private func removedMuseIDs(path: String, list: String?) -> Set<UUID> {
    let fileIDs = b.state.museRemovedByFile?[path] ?? []
    return fileIDs.union(list.flatMap { b.state.museRemovedByList?[$0] } ?? [])
  }

  func removeMirrorItem(_ item: MusePlan.Item, path: String) {
    guard !ready, path == museFile?["path"], museItems.contains(where: { $0.id == item.id }) else { return }
    if b.state.museRemovedByFile == nil { b.state.museRemovedByFile = [:] }
    b.state.museRemovedByFile?[path, default: []].insert(item.id)
    museItems.removeAll { $0.id == item.id }
    applyMirrorCounts(museItems, path: path)
    b.state.taskStarts?.removeValue(forKey: MusePlan.rewardKey(item.id))
    b.taskCompanion.discard(id: MusePlan.rewardKey(item.id))
    b.persist()
  }

  func restoreMirror(path: String) {
    guard let cache = b.state.lastMuseList, cache.path == path else { return }
    let removed = removedMuseIDs(path: path, list: b.c.listID)
    museItems = cache.items(in: b.state).filter { !removed.contains($0.id) }
    if applyMirrorCounts(museItems, path: path) { b.persist() }
    museExportDate = cache.modified
    museStatus = "正在核對 Muse，上次的待辦已載入。"
  }

  var museCompletionDates: [String: Date] {
    guard let path = museFile?["path"] else { return [:] }
    return b.state.museCompletedAt?[path] ?? [:]
  }

  @discardableResult
  private func applyMirrorCounts(_ items: [MusePlan.Item], path: String) -> Bool {
    let dates = b.state.museCompletedAt?[path] ?? [:]
    let calendar = Calendar(identifier: .gregorian)
    var counts: [Date: DayCount] = [:]
    for item in items {
      let due = MusePlan.components(item.due).flatMap { calendar.date(from: $0) }
      DayCount.record(due: due, completed: item.completed ? dates[item.id.uuidString] : nil, config: b.c, in: &counts)
    }
    let first = Calendar.current.startOfDay(for: b.state.day)
    let pending = counts.filter { $0.key >= first }
    guard pending != b.state.counts || b.state.museCountSource != path else { return false }
    b.state.counts = pending
    b.state.museCountSource = path
    return true
  }

  func readMirror(_ url: URL, binding: [String: String]) {
    importingPlan = true
    let cached = lastMirrorData
    DispatchQueue.global(qos: .utility).async {
      let result = Result { try MuseExport(url: url, matching: cached) }
      DispatchQueue.main.async {
        defer { self.importingPlan = false }
        guard self.museFile == binding, !self.ready, self.isMirrorBinding(binding) else { return }
        do {
          let file = try result.get()
          if self.museExportDate != file.modified { self.museExportDate = file.modified }
          let status = "已連結 Muse 空間"
          if self.museStatus != status { self.museStatus = status }
          guard let plan = file.plan else {
            let removed = self.removedMuseIDs(path: url.path, list: self.b.c.listID)
            if self.museItems.contains(where: { removed.contains($0.id) }) {
              self.museItems.removeAll { removed.contains($0.id) }
            }
            if self.b.state.museCountSource != url.path, self.applyMirrorCounts(self.museItems, path: url.path) {
              self.b.persist()
            }
            if var cache = self.b.state.lastMuseList, cache.path == url.path, cache.modified != file.modified {
              cache.modified = file.modified
              self.b.state.lastMuseList = cache
              self.b.persist()
            }
            return
          }
          let observation = self.visiblePlan(plan, path: url.path, list: self.b.c.listID).observe(state: &self.b.state, source: url.path)
          self.b.state.lastMuseList = MuseCachedList(path: url.path, ids: observation.visible.map(\.id), modified: file.modified)
          self.applyMirrorCounts(observation.visible, path: url.path)
          for item in observation.rewards { self.b.feed(PlanImporter.size(item.title, self.b.c)) }
          self.b.persist()
          self.museItems = observation.visible
          if let activeID = self.b.taskCompanion.session?.taskID,
             let item = observation.visible.first(where: { MusePlan.rewardKey($0.id) == activeID }) {
            self.b.taskCompanion.reconcile(id: activeID, title: item.title, completed: item.completed, now: self.b.uptime)
          }
          self.lastMirrorData = file.data
        } catch {
          let detail = self.b.state.lastMuseList?.path == url.path ? "目前顯示上次成功讀取的清單。" : ""
          self.museStatus = "無法讀取 Muse 待辦檔。" + detail + error.localizedDescription
        }
      }
    }
  }
  func pickMuseFile(follow: Bool) {
    guard !importingPlan, ready || follow else { return }
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.json]
    panel.title = "選擇 Muse 的 Study Buddy 待辦檔"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    if ready, let target = selected {
      readMuse(url, target: target, mode: follow ? .connect : .once)
    } else {
      let binding = ["list": b.c.listID ?? "", "name": b.c.listName, "path": url.path]
      let prompt = NSAlert()
      prompt.messageText = "連結這份 Muse 待辦檔？"
      prompt.informativeText = "桌寵會顯示這份計畫。日後允許提醒事項時，也會更新「" + b.c.listName + "」清單。"
      prompt.addButton(withTitle: "連結")
      prompt.addButton(withTitle: "取消")
      guard prompt.runModal() == .alertFirstButtonReturn else { return }
      stopMuse()
      museFile = binding
      UserDefaults.standard.set(binding, forKey: "StudyBuddy.musePlan")
      configureMuseTimer()
    }
  }
  private func readMuse(_ url: URL, target: EKCalendar, mode: MuseRead) {
    importingPlan = true
    let list = target.calendarIdentifier, path = url.path
    let previous = mode == .follow ? lastMuseData : nil
    func current() -> Bool {
      ready && selected?.calendarIdentifier == list &&
        (mode != .follow || (museFile?["list"] == list && museFile?["path"] == path))
    }
    DispatchQueue.global(qos:.utility).async {
      let result = Result { try MuseExport(url: url, matching: previous) }
      DispatchQueue.main.async {
        guard current() else { self.importingPlan = false; return }
        do {
          let file = try result.get()
          let data = file.data
          if mode == .follow, self.museExportDate != file.modified { self.museExportDate = file.modified }
          guard let plan = file.plan else {
            self.importingPlan = false
            self.museStatus = "正在追蹤 " + url.lastPathComponent
            return
          }
          self.store.fetchReminders(matching:self.store.predicateForReminders(in:[target])) { reminders in
            DispatchQueue.main.async {
              defer { self.importingPlan = false }
              guard current(), let reminders else { return }
              do {
                let changes = try self.visiblePlan(plan, path: path, list: list).changes(in: reminders)
                if mode != .follow && (mode == .connect || !changes.isEmpty) {
                  guard self.confirmMuse(changes, target:target.title, file:url, follow:mode == .connect), current() else { return }
                }
                for (item, existing) in changes {
                  let r = existing ?? EKReminder(eventStore:self.store)
                  r.calendar = target
                  r.title = item.title
                  r.dueDateComponents = MusePlan.components(item.due)
                  if r.isCompleted != item.completed { r.isCompleted = item.completed }
                  r.url = MusePlan.marker(item)
                  try self.store.save(r,commit:false)
                }
                if !changes.isEmpty { try self.store.commit(); self.refresh() }
                if mode == .connect {
                  let settings = ["list":list,"path":path]
                  self.museFile = settings
                  self.museExportDate = file.modified
                  UserDefaults.standard.set(settings,forKey:"StudyBuddy.musePlan")
                  self.configureMuseTimer()
                }
                if mode != .once {
                  var history = self.b.state.museHistory?[url.path] ?? [:]
                  for item in plan.tasks where item.revision > (history[item.id.uuidString]?.revision ?? 0) {
                    history[item.id.uuidString] = item
                  }
                  if self.b.state.museHistory?[url.path] != history {
                    if self.b.state.museHistory == nil { self.b.state.museHistory = [:] }
                    self.b.state.museHistory?[url.path] = history
                    self.b.persist()
                  }
                  self.lastMuseData = data
                  let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                  if self.museReceipt?.digest != digest || self.museReceipt?.path != path ||
                    self.museReceipt?.list != list || !changes.isEmpty {
                    let receipt = MuseReceipt(path: path, list: list, digest: digest, checked: Date(),
                                              total: plan.tasks.count, updated: changes.count)
                    self.museReceipt = receipt
                    if let encoded = try? JSONEncoder().encode(receipt) {
                      UserDefaults.standard.set(encoded, forKey: MuseReceipt.key)
                    }
                  }
                }
                self.museStatus = mode == .once ? "已核對，更新 " + String(changes.count) + " 筆。" : "正在追蹤 " + url.lastPathComponent
              } catch {
                self.store.reset()
                self.refresh()
                self.museStatus = "Muse 更新失敗：" + error.localizedDescription
              }
            }
          }
        } catch {
          self.importingPlan = false
          self.museStatus = "無法讀取 Muse 待辦檔：" + error.localizedDescription
        }
      }
    }
  }
  private func confirmMuse(_ changes: [(item: MusePlan.Item, existing: EKReminder?)], target:String, file:URL, follow:Bool) -> Bool {
    let added = changes.filter { $0.existing == nil }.count
    let alert = NSAlert()
    alert.messageText = follow ? "持續將這份檔案更新到「" + target + "」？" : "更新「" + target + "」的 Muse 待辦？"
    alert.informativeText = file.lastPathComponent + " · 新增 " + String(added) + " 筆，更新 " + String(changes.count-added) + " 筆。"
    if follow { alert.informativeText += " 日後此檔案內的新項目與較高版本會自動套用，可在 Muse 待辦選單停止。" }
    if !changes.isEmpty {
      let box = NSScrollView(frame:NSRect(x:0,y:0,width:360,height:160))
      box.hasVerticalScroller = true
      let text = NSTextView(frame:box.bounds)
      text.isEditable = false
      text.isVerticallyResizable = true
      text.string = changes.map { ($0.item.completed ? "✓ " : "○ ") + $0.item.title + "　" + ($0.item.due ?? "未定日期") }.joined(separator:"\n")
      box.documentView = text
      alert.accessoryView = box
    }
    alert.addButton(withTitle:follow ? "連結並更新" : "匯入")
    alert.addButton(withTitle:"取消")
    return alert.runModal() == .alertFirstButtonReturn
  }
}
