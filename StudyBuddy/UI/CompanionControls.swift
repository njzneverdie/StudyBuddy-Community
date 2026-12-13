import SwiftUI

struct SessionChoice: View {
  let b: Buddy
  @ObservedObject var clock: TaskCompanion
  let taskID, title: String
  let editStart: () -> Void

  var body: some View {
    Menu {
      if clock.session == nil {
        ForEach(b.c.taskFocusMinutes, id: \.self) { minutes in
          Button("陪我做 " + Self.duration(minutes)) {
            clock.begin(id: taskID, title: title, minutes: minutes, now: b.uptime, activity: b.activity)
          }
        }
        Divider()
      }
      Button("設定開始時間…", action: editStart)
    } label: {
      Label("陪伴與排程", systemImage: "timer").labelStyle(.iconOnly)
    }
    .fixedSize().accessibilityLabel("陪伴與排程「" + title + "」").help("選擇陪伴時長或設定開始時間")
  }

  static func duration(_ minutes: Int) -> String {
    if minutes < 60 { return String(minutes) + " 分鐘" }
    let hours = String(minutes / 60) + " 小時"
    return minutes.isMultiple(of: 60) ? hours : hours + " " + String(minutes % 60) + " 分鐘"
  }
}

struct CompanionControls: View {
  let b: Buddy
  @ObservedObject var clock: TaskCompanion

  var body: some View {
    if let session = clock.session {
      VStack(alignment: .leading, spacing: 5) {
        Label(session.title, systemImage: "timer").font(.headline).lineLimit(2)
        TimelineView(.periodic(from: .now, by: b.c.companion.clockSeconds)) { _ in
          let elapsed = clock.earned(at: b.uptime)
          let unlimited = session.openEnded == true
          let seconds = unlimited ? Int(elapsed) : Int(ceil(max(0, session.goalSeconds - elapsed)))
          let status = clock.paused ? "已暫停" : (clock.start == nil ? "等你回來" : "陪你進行中")
          Text(status + String(format: unlimited ? " · 已陪伴 %d:%02d" : " · 還有 %d:%02d", seconds / 60, seconds % 60))
            .font(.callout.monospacedDigit())
        }
        HStack {
          Button(clock.paused ? "繼續陪伴" : "暫停") {
            clock.setPaused(!clock.paused, now: b.uptime, activity: b.activity)
          }
          Button("結束這次陪伴") { clock.finish(.user, now: b.uptime) }
        }
      }.frame(maxWidth: .infinity, alignment: .leading)
    } else {
      PaintingGiftView(buddy: b)
      Button {
        clock.beginPainting(title:b.c.atelier.freeSessionTitle, now:b.uptime, activity:b.activity)
      } label: { Label("開始陪讀畫畫", systemImage:"paintpalette") }
    }
  }
}

struct CompanionDurationDraft {
  enum Choice: Equatable { case reminder, preset(Int), custom }
  var choice: Choice
  var hours: String
  var minutes: String

  init(_ total: Int?, presets: [Int]) {
    if let total {
      choice = presets.contains(total) ? .preset(total) : .custom
    } else { choice = .reminder }
    let initial = total ?? 60
    hours = String(initial / 60)
    minutes = String(initial % 60)
  }

  var total: Int? {
    switch choice {
    case .reminder: return nil
    case .preset(let value): return value
    case .custom:
      guard let h = Int(hours.isEmpty ? "0" : hours), (0...24).contains(h),
            let m = Int(minutes.isEmpty ? "0" : minutes), (0..<60).contains(m) else { return nil }
      let value = h * 60 + m
      return (1...1440).contains(value) ? value : nil
    }
  }
  var valid: Bool { choice == .reminder || total != nil }
}

struct ScheduleDurationPicker: View {
  let presets: [Int]
  @Binding var draft: CompanionDurationDraft

  private func option(_ title: String, choice: CompanionDurationDraft.Choice) -> some View {
    Button { draft.choice = choice } label: {
      HStack(spacing: 2) {
        if draft.choice == choice { Image(systemName: "checkmark").imageScale(.small) }
        Text(title)
      }.frame(maxWidth: .infinity)
    }
    .buttonStyle(.bordered)
    .tint(draft.choice == choice ? .accentColor : .secondary)
    .accessibilityAddTraits(draft.choice == choice ? .isSelected : [])
  }

  var body: some View {
    VStack(alignment: .leading) {
      Text("連續陪讀時長").font(.subheadline.bold())
      Grid {
        ForEach(Array(stride(from: 0, to: presets.count, by: 3)), id: \.self) { offset in
          GridRow {
            ForEach(presets.dropFirst(offset).prefix(3), id: \.self) { value in
              option(SessionChoice.duration(value), choice: .preset(value))
            }
          }
        }
        GridRow {
          option("自訂時長", choice: .custom)
          option("只提醒", choice: .reminder)
        }
      }
      if draft.choice == .custom {
        HStack {
          TextField("時", text: $draft.hours).accessibilityLabel("自訂小時")
          Text("小時")
          TextField("分", text: $draft.minutes).accessibilityLabel("自訂分鐘")
          Text("分鐘")
        }
        if !draft.valid { Text("請輸入 1 分鐘至 24 小時，分鐘欄填 0 至 59。").font(.caption) }
      }
    }
  }
}
