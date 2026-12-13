import SwiftUI

// A tasting only sees menu data and portraits. It cannot change the pet's meals or rewards.
struct MealPreview: View {
  let meal: DailyLife.Meal
  let idle, eating: NSImage?
  let duration, fps: Double
  @State private var selection: Int?
  @State private var lastBite: Date?
  @State private var animating = false
  @Environment(\.dismiss) private var dismiss
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text(meal.name + "試吃").font(.title2.bold())
        Spacer()
        Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
      }
      Text("選一道菜看牠的反應。正式餐點照原本作息供應。")
        .font(.callout).foregroundStyle(.secondary)
      TimelineView(.animation(minimumInterval: 1 / fps, paused: !animating || reduceMotion)) { timeline in
        let elapsed = lastBite.map { max(0, timeline.date.timeIntervalSince($0)) } ?? 0
        GeometryReader { geo in
          let width = geo.size.width, height = geo.size.height
          let tableWidth = width * 0.53, left = width * 0.40
          ZStack {
            Capsule().fill(Color.secondary.opacity(0.10))
              .frame(width: width * 0.9, height: height * 0.09).position(x: width / 2, y: height * 0.88)
            if let pet = animating ? (eating ?? idle) : idle {
              Image(nsImage: pet).resizable().scaledToFit()
                .frame(width: width * 0.34, height: height * 0.9)
                .position(x: width * 0.27, y: height * 0.51)
            } else {
              Image(systemName: "dog.fill").font(.system(size: height * 0.48))
                .foregroundStyle(.brown).position(x: width * 0.27, y: height * 0.62)
            }
            BuffetView(dishes: meal.dishes, time: animating && !reduceMotion ? elapsed : 0, name: meal.name)
              .frame(width: tableWidth, height: height * 0.72)
              .position(x: left + tableWidth / 2, y: height * 0.59)
            if animating, let selection, meal.dishes.indices.contains(selection) {
              let progress = reduceMotion ? 1 : min(1, elapsed / duration)
              let fromX = left + (Double(selection) + 0.5) * tableWidth / Double(meal.dishes.count)
              Text(verbatim: meal.dishes[selection].symbol).font(.title2)
                .position(x: fromX + (width * 0.32 - fromX) * progress,
                          y: height * (0.56 - sin(progress * .pi) * 0.27))
            }
          }
        }
      }.frame(height: 112).accessibilityHidden(true)
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 85), alignment: .leading)], alignment: .leading) {
        ForEach(meal.dishes.indices, id: \.self) { index in
          let dish = meal.dishes[index]
          Button {
            selection = index
            lastBite = Date()
            animating = true
          } label: {
            Text(verbatim: dish.symbol + " " + dish.name)
          }.accessibilityLabel(dish.name)
        }
      }
      if let selection, meal.dishes.indices.contains(selection) {
        Text(verbatim: meal.dishes[selection].reaction).foregroundStyle(.primary)
      }
    }.padding(20).frame(width: 410)
      .task(id: lastBite) {
        guard lastBite != nil else { return }
        try? await Task.sleep(for: .seconds(duration))
        if !Task.isCancelled { animating = false }
      }
  }
}
