import AppKit
import SwiftUI

// Only weekly aggregates reach this view. Journal entries and task titles stay on the Mac.
struct WeekPostcard: View {
  let week: [Date]
  let days: [RecapDay?]
  let dog: NSImage?
  private let ink = Color(red: 0.13, green: 0.23, blue: 0.18)
  private let moss = Color(red: 0.25, green: 0.42, blue: 0.34)
  private let paper = Color(red: 0.98, green: 0.96, blue: 0.90)
  private let weekdays = ["一", "二", "三", "四", "五", "六", "日"]

  var body: some View {
    let total = days.compactMap { $0 }.reduce(into: RecapDay()) { $0.merge($1) }
    let peak = max(1, days.compactMap { $0?.focusSeconds }.max() ?? 0)
    VStack(alignment: .leading, spacing: 14) {
      HStack(alignment: .top) {
        VStack(alignment: .leading, spacing: 8) {
          Text("StudyBuddy").font(.system(size: 18, weight: .semibold, design: .rounded)).foregroundStyle(moss)
          Text("一週陪伴手記").font(.system(size: 34, weight: .bold, design: .serif))
          if let start = week.first, let end = week.last {
            Text(start.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits)) + " – " +
                 end.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits))).font(.callout.monospacedDigit()).foregroundStyle(moss)
          }
        }
        Spacer()
        ZStack {
          Circle().fill(Color(red: 0.91, green: 0.86, blue: 0.68))
          if let dog { Image(nsImage: dog).resizable().aspectRatio(contentMode: .fit) }
          else { Image(systemName: "pawprint.fill").font(.system(size: 36)).foregroundStyle(moss) }
        }.frame(width: 90, height: 90)
      }
      HStack {
        metric("陪讀分鐘", RecapDay.minutesLabel(total.focusSeconds))
        metric("完成待辦", String(total.tasks))
        metric("健身組數", String(total.workouts.values.reduce(0, +)))
        metric("收成份數", String(total.harvests))
      }
      Divider()
      Text("每日陪讀（分鐘）").font(.caption.bold()).foregroundStyle(moss)
      HStack(alignment: .bottom, spacing: 8) {
        ForEach(days.indices, id: \.self) { index in
          let seconds = days[index]?.focusSeconds ?? 0
          VStack(spacing: 3) {
            Text(days[index] == nil ? "—" : RecapDay.minutesLabel(seconds)).font(.caption2.monospacedDigit())
            RoundedRectangle(cornerRadius: 2).fill(seconds > 0 ? moss : moss.opacity(0.2))
              .frame(height: max(2, 26 * seconds / peak))
            Text("週" + weekdays[index]).font(.caption2)
          }.frame(maxWidth: .infinity)
        }
      }
    }.padding(24).frame(width: 520).foregroundStyle(ink).background(paper)
      .environment(\.locale, Locale(identifier: "zh_Hant_TW"))
      .environment(\.colorScheme, .light)
  }

  private func metric(_ label: String, _ value: String) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(value).font(.system(size: 25, weight: .bold, design: .rounded)).monospacedDigit()
      Text(label).font(.caption).foregroundStyle(moss)
    }.frame(maxWidth: .infinity, alignment: .leading)
  }

  @MainActor func png(pixelWidth: Int) throws -> Data {
    let renderer = ImageRenderer(content: self)
    renderer.scale = CGFloat(pixelWidth) / 520
    guard let image = renderer.cgImage,
          let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    else { throw CocoaError(.fileWriteUnknown) }
    return data
  }
}
