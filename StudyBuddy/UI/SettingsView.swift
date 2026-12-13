import ServiceManagement
import SwiftUI

struct SettingsView: View {
  @ObservedObject var service: RemindersService
  @State var draft: Config
  @State var study: String
  @State var distraction: String
  @State var login = SMAppService.mainApp.status == .enabled
  @State var note = ""
  @State var reset = false
  init(service: RemindersService) {
    self.service = service
    let c = service.b.c
    _draft = State(initialValue: c)
    _study = State(initialValue: c.study.joined(separator: "\n"))
    _distraction = State(initialValue: c.distraction.joined(separator: "\n"))
  }
  var body: some View {
    Form {
      Section("讀書清單") {
        if !service.calendars.isEmpty {
          Picker(
            "提醒事項清單",
            selection: Binding(
              get: { draft.listID ?? "" },
              set: { id in
                if let match = service.calendars.first(where: { $0.calendarIdentifier == id }) {
                  draft.listID = id
                  draft.listName = match.title
                }
              })
          ) {
            Text("依名稱選擇或建立").tag("")
            ForEach(service.calendars, id: \.calendarIdentifier) {
              Text($0.title + " · " + $0.source.title).tag($0.calendarIdentifier)
            }
          }
        }
        TextField(
          "清單名稱",
          text: Binding(
            get: { draft.listName },
            set: {
              draft.listName = $0
              draft.listID = nil
            }))
      }
      Section("活動關鍵字 · 每行一個") {
        HStack {
          editor("唸書", $study)
          editor("分心", $distraction)
        }
      }
      Section("作息與每日目標") {
        Stepper("睡眠開始　\(draft.sleepStart) 時", value: $draft.sleepStart, in: 0...23)
        Stepper("睡眠結束　\(draft.sleepEnd) 時", value: $draft.sleepEnd, in: 0...23)
        TextField("每日陪讀分鐘", value: $draft.goal, format: .number)
        HStack {
          Text("休息日")
          Spacer()
          ForEach(1...7, id: \.self) { day in
            Toggle(
              ["日", "一", "二", "三", "四", "五", "六"][day - 1],
              isOn: Binding(
                get: { draft.restDays.contains(day) },
                set: { active in
                  draft.restDays.removeAll { $0 == day }
                  if active { draft.restDays.append(day) }
                })
            ).toggleStyle(.button)
          }
        }
      }
      Section {
        Toggle(
          "登入 Mac 時開啟 StudyBuddy",
          isOn: Binding(
            get: { login },
            set: { enabled in
              Task { @MainActor in
                do {
                  if enabled {
                    try SMAppService.mainApp.register()
                  } else {
                    try await SMAppService.mainApp.unregister()
                  }
                  login = SMAppService.mainApp.status == .enabled
                  note =
                    SMAppService.mainApp.status == .requiresApproval
                    ? "請到系統設定 → 一般 → 登入項目允許 StudyBuddy。" : ""
                } catch { note = error.localizedDescription }
              }
            }))
        HStack {
          Button("開啟素材資料夾") { NSWorkspace.shared.open(service.b.sprites.folder) }
          Spacer()
          Button("重置寵物…", role: .destructive) { reset = true }
        }
      }
      HStack {
        Text(note).foregroundStyle(.secondary)
        Spacer()
        Button("儲存設定", action: save).keyboardShortcut("s")
      }
    }.formStyle(.grouped).frame(
      width: draft.appearance.settingsWidth, height: draft.appearance.settingsHeight
    )
    .alert("重置這隻寵物？", isPresented: $reset) {
      Button("取消", role: .cancel) {}
      Button("重置", role: .destructive) {
        let b = service.b
        b.cancelHobby()
        b.queuedHobby = nil
        b.tasteInvitation = nil
        b.state.resetPet(b.c, now: Date())
        b.persist()
        service.refresh()
        note = "寵物已重置。"
      }
    } message: {
      Text("飽足、心情、肌肉與陪讀紀錄將回到初始值。提醒事項、Muse 待辦與已餵食紀錄會保留。")
    }
  }
  func editor(_ title: String, _ text: Binding<String>) -> some View {
    VStack(alignment: .leading) {
      Text(title).font(.caption)
      TextEditor(text: text).frame(height: draft.appearance.keywordEditorHeight).border(
        .secondary.opacity(draft.appearance.editorBorderOpacity))
    }
  }
  func save() {
    draft.listName = draft.listName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !draft.listName.isEmpty, draft.goal > 0, draft.sleepStart != draft.sleepEnd else {
      note = "請填寫清單名稱、正數目標，並選擇不同的起訖時間。"
      return
    }
    func terms(_ input: String) -> [String] {
      input.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
    }
    draft.study = terms(study)
    draft.distraction = terms(distraction)
    do {
      let b = service.b
      b.settle(b.activity)
      try Disk.save(draft, to: Disk.configURL)
      b.c = draft
      b.state.day = StatEngine.day(Date(), draft)
      b.persist()
      service.refresh()
      note = "設定已儲存。"
    } catch { note = error.localizedDescription }
  }
}
