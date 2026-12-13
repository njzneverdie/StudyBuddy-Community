import SwiftUI

struct DayAgendaView: View {
  let buddy: Buddy
  let state: PetState
  @State private var tasting: DailyLife.Meal?
  var body: some View {
    TimelineView(.everyMinute) { clock in
      let now = clock.date
      let entries = buddy.c.agenda(at: now, state: state)
      VStack(alignment: .leading, spacing: 8) {
        HStack {
          Text(now.formatted(.dateTime.month().day().weekday(.wide))).font(.headline)
          Spacer()
          Menu("試看餐桌") {
            ForEach(buddy.c.dailyLife.meals) { meal in
              Button(meal.name) {
                var table = meal
                if (state.basket ?? 0) > 0 { table.dishes.append(buddy.c.journal.crop) }
                tasting = table
              }
            }
          }.fixedSize()
        }
        let count = state.taskCounts(on: state.day, config: buddy.c)
        let required = count.requiredCompletions(buddy.c)
        let rest = buddy.c.restDays.contains(Calendar.current.component(.weekday, from: state.day))
        let met = state.studyMinutes >= buddy.c.goal || count.done >= required
        VStack(alignment: .leading, spacing: 2) {
          Text(rest ? "今天是休息日" : (met ? "今日目標已達成" : "今日目標"))
            .font(.subheadline.bold())
          Text("陪讀 " + String(Int(state.studyMinutes)) + " / " + buddy.c.goal.formatted() + " 分鐘，或完成待辦 " + String(count.done) + " / " + String(required) + " 件")
            .font(.caption.monospacedDigit())
        }.accessibilityElement(children: .combine)
        Text("今日穿搭　" + (buddy.outfit(on: now)?.name ?? "原本毛色"))
          .font(.callout).foregroundStyle(.secondary)
        List(entries) { entry in
          HStack(alignment: .top, spacing: 10) {
            Image(systemName: entry.icon).frame(width: 22).foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
              Text(entry.title).font(.headline)
              Text(timeRange(entry)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
              if !entry.detail.isEmpty { Text(entry.detail).font(.caption) }
            }
            Spacer()
            Text(entry.status).font(.caption)
              .foregroundStyle(entry.phase == .available ? Color.accentColor : Color.secondary)
          }.padding(.vertical, 3).accessibilityElement(children: .combine)
        }
      }
    }.sheet(item: $tasting) { meal in
      let stage = state.stage(buddy.c), physique = state.physique(buddy.c)
      MealPreview(meal: meal,
                  idle: buddy.sprites.sprite(stage: stage, action: "idle", index: 1) ?? buddy.sprites.builtIn.image(action: "idle", physique: physique),
                  eating: buddy.sprites.sprite(stage: stage, action: "eat", index: 1) ?? buddy.sprites.builtIn.image(action: "eat", physique: physique),
                  duration: buddy.c.dailyLife.eatingSeconds, fps: buddy.c.fps)
    }
  }
  private func timeRange(_ entry: AgendaEntry) -> String {
    let separateDays = !Calendar.current.isDate(entry.start, inSameDayAs: entry.end)
    return entry.start.formatted(date: .omitted, time: .shortened) + " – " + (separateDays ? "隔天 " : "") + entry.end.formatted(date: .omitted, time: .shortened)
  }
}
