import SwiftUI

struct StatusCardView: View {
  @ObservedObject var b: Buddy
  var body: some View {
    let s = b.state
    let c = b.c
    let stage = s.stage(c)
    let lower = c.stages[stage - 1]
    let progress = stage == c.stages.count ? 1 : (s.xp - lower) / (c.stages[stage] - lower)
    VStack(alignment: .leading, spacing: c.appearance.cardSpacing) {
      HStack {
        Text(s.label(c)).bold()
        Spacer()
        Text(Date.now, style: .time).monospacedDigit()
      }
      meter("飽足", s.food / c.maximum, .orange)
      meter("心情", s.mood / c.maximum, .mint)
      meter("體力", s.vitality, .blue)
        .accessibilityLabel("體力，" + s.bodyConditionLabel(c))
      Text(s.bodyConditionLabel(c) + " · " + s.vitality.formatted(.percent.precision(.fractionLength(0))))
        .font(.caption2).foregroundStyle(.secondary)
      meter("肌肉 Lv. " + String(stage), progress, .indigo)
      Text("\(b.activity.rawValue)  ·  今日陪讀 \(Int(s.studyMinutes)) 分").font(.caption)
      Text("肌肉經驗 " + s.xp.formatted(.number.precision(.fractionLength(1))) + " XP").font(.caption2)
        .foregroundStyle(.secondary)
      let rule = c.companion
      let left = Int(ceil(max(0, rule.focusSeconds - Double(b.focusSecond))))
      let goal = b.focus.rep(b.uptime, rule).map {
        (b.exerciseIndex.map { c.dailyLife.exercises[$0].name } ?? "健身") + " " + String($0) + "/"
          + String(rule.reps)
      }
      Text(
        (goal ?? String(format: "連續專注還差 %d:%02d", left / 60, left % 60)) + " · 已練 "
          + String(s.completedSets ?? 0) + " 組"
      ).font(.caption)
      PlannedStatus(clock: b.taskCompanion)
      if !b.trusted {
        Text("僅依 App 分類。可在系統設定 → 隱私權與安全性 → 輔助使用，允許 StudyBuddy 讀取視窗標題。").font(.caption2)
          .foregroundStyle(.secondary)
      }
    }.padding().frame(width: c.appearance.cardWidth)
  }
  func meter(_ name: String, _ fraction: Double, _ color: Color) -> some View {
    HStack {
      Text(name).font(.caption).frame(width: b.c.appearance.barLabelWidth, alignment: .leading)
      ProgressView(value: min(1, max(0, fraction))).tint(color)
    }
  }
}

private struct PlannedStatus: View {
  @ObservedObject var clock: TaskCompanion
  var body: some View {
    if let session = clock.session {
      Label {
        Text((clock.paused || clock.start == nil ? "待續 · " : "正在陪你 · ") + session.title).lineLimit(2)
      } icon: { Image(systemName: "timer") }
      .font(.caption)
    }
  }
}
