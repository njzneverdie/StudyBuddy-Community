import SwiftUI
import UniformTypeIdentifiers

struct JournalView: View {
  let b: Buddy
  @State private var state: PetState
  private enum Page { case notes, agenda, recap }
  @State private var page: Page = .notes
  @State private var weeksBack = 0
  @State private var copied: String?
  @State private var exportMessage: String?

  init(b: Buddy) {
    self.b = b
    _state = State(initialValue: b.state)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Label("吉娃娃的生活手帳", systemImage: "book.pages").font(.title2.bold())
        Spacer()
        Label(String(state.basket ?? 0) + "／" + String(b.c.journal.basketCapacity),
              systemImage: "basket").help("收成籃")
        if b.canHarvest {
          Button("採收" + b.c.journal.crop.name) { b.harvest(at: Date(), byHand: true) }
        }
      }
      Picker("手帳頁面", selection: $page) {
        Text("生活紀錄").tag(Page.notes)
        Text("今日作息").tag(Page.agenda)
        Text("每週回顧").tag(Page.recap)
      }.pickerStyle(.segmented)
      if page == .agenda {
        DayAgendaView(buddy: b, state: state)
      } else if page == .recap {
        TimelineView(.periodic(from: .now, by: 60)) { context in
          recap(on: context.date)
        }
      } else if let notes = state.notes, !notes.isEmpty {
        List(notes.sorted { $0.date > $1.date }) { note in
          HStack(alignment: .firstTextBaseline) {
            Text(note.symbol)
            Text(note.text)
            Spacer()
            Text(note.date.formatted(date: .abbreviated, time: .shortened))
              .foregroundStyle(.secondary).font(.caption)
          }.padding(.vertical, 3)
        }
      } else {
        Text("下一次收成、用餐、健身或完成待辦時，這裡會留下第一筆紀錄。").foregroundStyle(.secondary)
      }
      Spacer(minLength: 0)
    }
    .onChange(of: weeksBack) { _, _ in exportMessage = nil }
    .padding(18).frame(minWidth: 460, minHeight: 420)
    .onReceive(b.$state.removeDuplicates { old, new in
      old.day == new.day && old.counts == new.counts && Int(old.studyMinutes) == Int(new.studyMinutes) &&
        (old.studyMinutes >= b.c.goal) == (new.studyMinutes >= b.c.goal) &&
        old.basket == new.basket && old.gardenVisits == new.gardenVisits &&
        old.notes == new.notes && old.recapDays == new.recapDays && old.lastMeals == new.lastMeals &&
        old.lastWashDays == new.lastWashDays && old.lastLoungeWeekend == new.lastLoungeWeekend && old.dailyLook == new.dailyLook
    }) { state = $0 }
  }

  private func recap(on now: Date) -> some View {
    let cal = RecapCalendar.local
    let dates = RecapCalendar.week(of: now, offset: -weeksBack, calendar: cal)
    let measuredDays = dates.map { state.recapDays?[RecapCalendar.key($0, cal)] }
    let days = measuredDays.map { $0 ?? RecapDay() }
    let total = days.reduce(into: RecapDay()) { $0.merge($1) }
    let minutes = RecapDay.minutesLabel(total.focusSeconds)
    let hasStats = dates.contains { state.recapDays?[RecapCalendar.key($0, cal)] != nil }
    let sets = total.workouts.values.reduce(0, +)
    let range = dates[0].formatted(.dateTime.month().day()) + " – " + dates[6].formatted(.dateTime.month().day())
    let end = cal.date(byAdding: .day, value: 1, to: dates[6])!
    let weekNotes = (state.notes ?? []).filter { $0.date >= dates[0] && $0.date < end }.sorted { $0.date > $1.date }
    let report = "StudyBuddy 每週回顧 " + range + "\n陪讀 \(minutes) 分鐘 · 完成 \(total.tasks) 項待辦 · 健身 \(sets) 組 · 收成 \(total.harvests) 份"
    return VStack(alignment: .leading, spacing: 12) {
      HStack {
        Button { weeksBack += 1 } label: { Image(systemName: "chevron.backward") }
          .disabled(weeksBack + 1 >= b.c.recap.retainedWeeks).accessibilityLabel("上一週")
        Text(range).font(.headline)
        Button { weeksBack -= 1 } label: { Image(systemName: "chevron.forward") }
          .disabled(weeksBack == 0).accessibilityLabel("下一週")
        Spacer()
        Button(copied == report ? "已複製" : "複製摘要") {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(report, forType: .string)
          copied = report
        }.disabled(!hasStats)
        Button("存圖卡…") { saveCard(dates: dates, days: measuredDays) }
          .disabled(!hasStats)
      }
      if let exportMessage { Text(exportMessage).font(.caption).foregroundStyle(.secondary) }
      if !hasStats {
        Text("這週還沒有生活紀錄。下一段陪讀或下一次收成就會記在這裡。")
          .foregroundStyle(.secondary)
      } else {
        HStack {
          metric("陪讀分鐘", minutes)
          metric("完成待辦", String(total.tasks))
          metric("健身組數", String(sets))
          metric("收成份數", String(total.harvests))
        }
        Text("每日陪讀（分鐘）").font(.caption).foregroundStyle(.secondary)
        let peak = max(1, days.map(\.focusSeconds).max() ?? 0)
        HStack(alignment: .bottom) {
          ForEach(dates.indices, id: \.self) { index in
            let seconds = days[index].focusSeconds
            let measured = state.recapDays?[RecapCalendar.key(dates[index], cal)] != nil
            let label = measured ? RecapDay.minutesLabel(seconds) : "—"
            VStack(spacing: 3) {
              Text(label).font(.caption.monospacedDigit())
              RoundedRectangle(cornerRadius: 2).fill(.teal)
                .frame(width: 18, height: seconds > 0 ? max(1, 32 * seconds / peak) : 0)
              Text(dates[index].formatted(.dateTime.weekday(.abbreviated))).font(.caption)
            }.frame(maxWidth: .infinity)
             .accessibilityElement(children: .ignore)
             .accessibilityLabel(dates[index].formatted(.dateTime.month().day()) + (measured ? "，陪讀 \(label) 分鐘" : "，尚無紀錄"))
          }
        }
        Divider()
        Text("最常練的動作　" + RecapDay.leaders(total.workouts))
        Text("餐桌常客　" + RecapDay.leaders(total.dishes))
      }
      if !weekNotes.isEmpty {
        Text("這週的手帳").font(.headline)
        List(weekNotes) { note in
          HStack {
            Text(note.symbol)
            Text(note.text)
            Spacer()
            Text(note.date.formatted(.dateTime.month().day())).foregroundStyle(.secondary)
          }
        }.frame(minHeight: 70)
      }
    }
  }

  @MainActor private func saveCard(dates: [Date], days: [RecapDay?]) {
    exportMessage = nil
    guard let start = dates.first else { return }
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.png]
    panel.nameFieldStringValue = "StudyBuddy-" + String(RecapCalendar.key(start, RecapCalendar.local)) + ".png"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    let dog = b.sprites.sprite(stage: state.stage(b.c), action: "idle", index: 1)
      ?? b.sprites.builtIn.image(action: "idle", physique: state.physique(b.c))
    do {
      try WeekPostcard(week: dates, days: days, dog: dog).png(pixelWidth: b.c.recap.postcardPixels).write(to: url, options: .atomic)
      exportMessage = "已儲存 " + url.lastPathComponent
    } catch {
      exportMessage = "無法儲存圖卡。" + error.localizedDescription
    }
  }

  private func metric(_ title: String, _ value: String) -> some View {
    VStack(alignment: .leading) {
      Text(value).font(.title2.bold().monospacedDigit())
      Text(title).font(.caption).foregroundStyle(.secondary)
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
}
