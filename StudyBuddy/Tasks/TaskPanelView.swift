import EventKit
import SwiftUI

struct TaskPanelView: View {
  @ObservedObject var service: RemindersService
  private let usageSummary: AnyView?
  private let close: (() -> Void)?
  @State private var scope: TaskScope = .today
  @State private var title = ""
  @State private var usesStart = false
  @State private var newStart = Date()
  @State private var newDuration: CompanionDurationDraft
  @State private var editDuration: CompanionDurationDraft
  @State private var editingID: String?
  @State private var editDate = Date()
  @State private var deletionID: String?
  @State private var copiedPath: String?
  @State private var launchIssue = false
  @State private var size: String
  init(service: RemindersService, usageSummary: AnyView? = nil, close: (() -> Void)? = nil) {
    self.service = service
    self.usageSummary = usageSummary
    self.close = close
    let presets = service.b.c.taskFocusMinutes
    _newDuration = State(initialValue: CompanionDurationDraft(presets.first, presets: presets))
    _editDuration = State(initialValue: CompanionDurationDraft(nil, presets: presets))
    _size = State(initialValue: service.b.c.defaultSize)
  }
  var body: some View {
    VStack(alignment: .leading, spacing: service.b.c.appearance.taskSpacing) {
      HStack {
        Text(service.b.c.listName).font(.title2.bold())
        Spacer()
        Button {
          service.refresh()
          service.pollMuse()
        } label: {
          Image(systemName: "arrow.clockwise")
        }.help("重新整理")
        if let close {
          Button(action: close) { Image(systemName: "xmark") }
            .accessibilityLabel("關閉待辦面板").help("關閉待辦面板")
        }
      }
      if let usageSummary { usageSummary }
      if let dream = service.morningDream(on: close == nil ? .list : .popover) {
        Label(dream, systemImage: "moon.stars").font(.callout)
          .fixedSize(horizontal: false, vertical: true)
      }
      if !service.message.isEmpty {
        Text(service.message).font(.callout).foregroundStyle(.secondary)
      }
      CompanionControls(b: service.b, clock: service.b.taskCompanion)
      Picker("待辦範圍", selection: $scope) {
        Text("今天").tag(TaskScope.today)
        Text("所有未完成").tag(TaskScope.open)
        Text("已完成").tag(TaskScope.completed)
      }.pickerStyle(.segmented).labelsHidden()
        .onChange(of: scope) { _, _ in deletionID = nil; editingID = nil }
      let fileMode = !service.ready && service.museFile != nil
      if fileMode {
        Text("Muse 空間待辦 · 到 Muse 勾選完成，桌寵收到更新後會吃點心。")
          .font(.callout)
      }
      let items = scope == .today ? service.rows : (scope == .open ? service.openTasks : service.completedTasks)
      let local = service.localItems(in: scope)
      ScrollViewReader { proxy in
        ScrollView {
          VStack(alignment: .leading, spacing: service.b.c.appearance.rowSpacing) {
            ForEach(local) { item in localRow(item) }
            if fileMode {
              let visible = scope.items(in: service.museItems, today: Date(), completedAt: service.museCompletionDates, starts: service.b.state.taskStarts ?? [:])
              if visible.isEmpty && local.isEmpty { Text("這個範圍目前沒有 Muse 待辦。").foregroundStyle(.secondary) }
              ForEach(visible) { item in
                let id = MusePlan.rewardKey(item.id)
                let start = service.b.state.taskStarts?[id]?.date
                HStack(alignment: .top) {
                  Image(systemName: item.completed ? "checkmark.circle.fill" : "circle")
                  VStack(alignment: .leading) {
                    Text(item.title).strikethrough(item.completed)
                    if let start { startLabel(start, id: id) }
                    Text(item.due.map { "到期 " + $0 } ?? "未定日期").font(.caption2).foregroundStyle(.secondary)
                  }
                  Spacer()
                  if !item.completed {
                    SessionChoice(b: service.b, clock: service.b.taskCompanion,
                                  taskID: id, title: item.title) { edit(id, start) }
                  }
                  trashButton(id: item.id.uuidString, title: item.title)
                }
                if deletionID == item.id.uuidString, let path = service.museFile?["path"] {
                  confirmation("從桌寵移除？Muse 空間會保留原項目。") {
                    service.removeMirrorItem(item, path: path)
                  }.id(item.id.uuidString)
                }
              }
            }
            if service.ready && items.isEmpty && local.isEmpty { Text("這個範圍目前沒有待辦。").foregroundStyle(.secondary) }
            ForEach(service.ready ? items : [], id: \.calendarItemIdentifier) { r in
              let id = service.companionID(r)
              let start = service.startDate(r)
              HStack {
                Button {
                  service.toggle(r)
                } label: {
                  HStack(alignment: .top) {
                    Image(systemName: r.isCompleted ? "checkmark.circle.fill" : "circle")
                    VStack(alignment:.leading) {
                      Text(r.title ?? "").strikethrough(r.isCompleted).multilineTextAlignment(.leading)
                      if let start { startLabel(start, id: id) }
                      if scope == .completed, let date = r.completionDate {
                        Text("完成於 " + date.formatted(date: .abbreviated, time: .shortened)).font(.caption2).foregroundStyle(.secondary)
                      } else if scope == .open {
                        Text(service.dueDate(r).map { "到期 " + $0.formatted(date: .abbreviated, time: .omitted) } ?? "未設截止日").font(.caption2).foregroundStyle(.secondary)
                      }
                    }
                    Spacer()
                  }
                }.buttonStyle(.plain)
                if !r.isCompleted {
                  SessionChoice(b: service.b, clock: service.b.taskCompanion,
                                taskID: id, title: r.title ?? "") { edit(id, start) }
                }
                trashButton(id: r.calendarItemIdentifier, title: r.title ?? "")
              }
              if deletionID == r.calendarItemIdentifier {
                confirmation("也會從 Apple 提醒事項刪除這一筆。") { service.delete(r) }
                  .id(r.calendarItemIdentifier)
              }
            }
          }.frame(maxWidth: .infinity, alignment: .leading)
        }.onChange(of: deletionID) { _, id in
          if let id { proxy.scrollTo(id, anchor: .bottom) }
        }
      }.frame(height: service.b.c.appearance.taskListHeight)
      Divider()
      if let id = editingID, let target = editingTarget(id) {
        Text(target.title).font(.headline).lineLimit(2)
        startEditor(id, current: target.date, save: target.save)
      } else {
        HStack {
          TextField(service.ready ? "新增待辦事項" : "新增本機待辦", text: $title).onSubmit { add() }
          Picker("份量", selection: $size) {
            ForEach(service.b.c.rewards.keys.sorted(), id: \.self) { Text($0).tag($0) }
          }.labelsHidden().frame(width: service.b.c.appearance.sizePickerWidth)
          Button(service.ready ? "新增" : "存至本機", action: add).disabled(usesStart && !newDuration.valid)
        }
        Toggle("指定開始時間", isOn: $usesStart).toggleStyle(.checkbox)
        if usesStart {
          datePicker($newStart)
          ScheduleDurationPicker(presets: service.b.c.taskFocusMinutes, draft: $newDuration)
        }
      }
      Menu("Muse 待辦") {
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: service.b.c.museAppBundleID) {
          Button("打開 Muse") { launchIssue = !NSWorkspace.shared.open(app) }
        }
        if let path = service.museFile?["path"], path.hasPrefix("/") {
          Button(copiedPath == path ? "已複製追蹤路徑" : "複製追蹤檔案路徑") {
            let board = NSPasteboard.general
            board.clearContents()
            if board.setString(path, forType: .string) { copiedPath = path }
          }
          Button("在 Finder 顯示追蹤檔案") {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
          }
        }
        Divider()
        Button("預覽並匯入一次…") { service.pickMuseFile(follow: false) }.disabled(!service.ready || service.importingPlan)
        Button("連結檔案，持續更新…") { service.pickMuseFile(follow: true) }.disabled(service.importingPlan)
        if service.museFile != nil { Button("停止追蹤檔案") { service.stopMuse() } }
      }
      if launchIssue { Text("無法開啟 Muse，請從「應用程式」打開。").font(.caption) }
      if !service.museStatus.isEmpty { Text(service.museStatus).font(.caption).foregroundStyle(.secondary) }
      if service.museFile != nil, let exported = service.museExportDate {
        Text("最近有效匯出 " + exported.formatted(date: .abbreviated, time: .shortened))
          .font(.caption).foregroundStyle(.secondary)
      }
      if service.ready, let receipt = service.museReceipt, let file = service.museFile,
         receipt.path == file["path"], receipt.list == file["list"] {
        Text("最近核對 " + receipt.checked.formatted(date: .abbreviated, time: .shortened)
             + " · 檔案 " + String(receipt.total) + " 筆 · 寫入 " + String(receipt.updated) + " 筆")
          .font(.caption).foregroundStyle(.secondary)
      }
      if !fileMode {
        Button("貼上計畫") {
          let text = NSPasteboard.general.string(forType: .string) ?? ""
          let lines = PlanImporter.lines(text, config: service.b.c)
          if lines.isEmpty { service.message = "請先複製多行待辦文字。" } else { _ = service.insert(lines) }
        }.disabled(!service.ready)
      }
    }.padding().frame(width: service.b.c.appearance.taskWidth)
      .onChange(of: editingID.flatMap { editingTarget($0)?.title } == nil) { _, missing in
        if missing { editingID = nil }
      }
  }
  @ViewBuilder private func localRow(_ item: LocalTodo) -> some View {
    let start = service.b.state.taskStarts?[item.key]?.date
    HStack {
      Button { service.toggleLocal(item) } label: {
        HStack(alignment: .top) {
          Image(systemName: item.completedAt != nil ? "checkmark.circle.fill" : "circle")
          VStack(alignment: .leading) {
            Text(item.title).strikethrough(item.completedAt != nil).multilineTextAlignment(.leading)
            Text("本機待辦").font(.caption2).foregroundStyle(.secondary)
            if let start { startLabel(start, id: item.key) }
          }
        }
      }.buttonStyle(.plain)
      Spacer()
      if item.completedAt == nil {
        SessionChoice(b: service.b, clock: service.b.taskCompanion, taskID: item.key, title: item.title) { edit(item.key, start) }
      }
      trashButton(id: item.key, title: item.title)
    }
    if deletionID == item.key {
      confirmation("刪除這台 Mac 上的待辦？") { service.deleteLocal(item) }.id(item.key)
    }
  }

  private func datePicker(_ date: Binding<Date>) -> some View {
    DatePicker("開始時間", selection: date, displayedComponents: [.date, .hourAndMinute])
      .datePickerStyle(.field).environment(\.locale, Locale(identifier: "zh_Hant_TW"))
  }

  private func startLabel(_ date: Date, id: String) -> some View {
    let schedule = service.b.state.taskStarts?[id]
    let status = schedule?.skipped == true ? " · 已略過" : schedule?.queued == true ? " · 等待中" : ""
    let duration = schedule?.focusMinutes.map { " · 陪讀 " + SessionChoice.duration($0) } ?? ""
    return Text("開始 " + date.formatted(.dateTime.year().month().day().hour().minute().locale(Locale(identifier: "zh_Hant_TW"))) + duration + status)
      .font(.caption).foregroundStyle(.secondary)
  }

  private func edit(_ id: String, _ current: Date?) {
    deletionID = nil
    editDate = current ?? Date()
    let presets = service.b.c.taskFocusMinutes
    let saved = service.b.state.taskStarts?[id]?.focusMinutes
    editDuration = CompanionDurationDraft(current == nil ? presets.first : saved, presets: presets)
    editingID = id
  }

  private typealias Target = (title: String, date: Date?, save: (Date?, Int?) -> Bool)

  private func editingTarget(_ id: String) -> Target? {
    if let item = service.b.state.localTodos?.first(where: { $0.key == id && $0.completedAt == nil }) {
      return (item.title, service.b.state.taskStarts?[id]?.date, { service.scheduleLocal(item, for: $0, minutes: $1) })
    }
    if service.ready, let r = service.openTasks.first(where: { service.companionID($0) == id }) {
      return (r.title ?? "", service.startDate(r), { service.schedule(r, for: $0, minutes: $1) })
    }
    if !service.ready, let item = service.museItems.first(where: { MusePlan.rewardKey($0.id) == id && !$0.completed }) {
      return (item.title, service.b.state.taskStarts?[id]?.date, { service.scheduleMirror(item, for: $0, minutes: $1) })
    }
    return nil
  }

  private func startEditor(_ id: String, current: Date?, save: @escaping (Date?, Int?) -> Bool) -> some View {
    VStack(alignment: .leading) {
      datePicker($editDate)
      ScheduleDurationPicker(presets: service.b.c.taskFocusMinutes, draft: $editDuration)
      HStack {
        Button("取消") { editingID = nil }
        if current != nil {
          Button("清除時間") { if save(nil, nil) { editingID = nil } }
        }
        Button("儲存排程") { if save(editDate, editDuration.total) { editingID = nil } }.disabled(!editDuration.valid)
      }
    }.id(id)
  }

  private func trashButton(id: String, title: String) -> some View {
    Button {
      editingID = nil
      deletionID = deletionID == id ? nil : id
    } label: {
      Image(systemName: "trash")
    }
    .fixedSize()
    .help("刪除待辦")
    .accessibilityLabel("刪除「" + title + "」")
  }

  private func confirmation(_ detail: String, action: @escaping () -> Void) -> some View {
    VStack(alignment: .leading) {
      Text(detail).font(.caption)
      HStack {
        Button("取消") { deletionID = nil }
        Button("確認刪除", role: .destructive) {
          deletionID = nil
          action()
        }
      }
    }
  }

  func add() {
    let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, !usesStart || newDuration.valid else { return }
    let name = "[\(size)] \(text)"
    let start = usesStart ? newStart : nil
    let minutes = usesStart ? newDuration.total : nil
    if service.ready {
      guard service.insert([name], start: start, minutes: minutes) else { return }
    } else {
      service.addLocal(name, start: start, minutes: minutes)
    }
    if usesStart && !Calendar.current.isDateInToday(newStart) { scope = .open }
    title = ""
    usesStart = false
    newStart = Date()
    let presets = service.b.c.taskFocusMinutes
    newDuration = CompanionDurationDraft(presets.first, presets: presets)
  }
}
