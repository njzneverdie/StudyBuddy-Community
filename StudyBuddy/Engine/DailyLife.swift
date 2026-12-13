import Foundation

struct DailyLife: Codable {
  struct Routine: Codable {
    var move: Exercise
    var name: String
  }
  typealias Dish = BuffetDish
  struct Meal: Codable, Identifiable {
    var id, name: String
    var startMinute, endMinute: Int
    var dishes: [Dish]

    func contains(minute: Int) -> Bool {
      if startMinute < endMinute { return (startMinute..<endMinute).contains(minute) }
      return minute >= startMinute || minute < endMinute
    }

    func occurrence(at date: Date, calendar: Calendar = .current) -> Date? {
      let parts = calendar.dateComponents([.hour, .minute], from: date)
      let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
      guard contains(minute: minute) else { return nil }
      let today = calendar.startOfDay(for: date)
      return minute >= startMinute ? today : calendar.date(byAdding: .day, value: -1, to: today)
    }
  }
  var hygiene: HygieneSettings
  var exercises: [Routine]
  var meals: [Meal]
  var previewReps: Int
  var tableWidth, tableHeight, mealSatiety, biteInterval, eatingSeconds: Double
  func meal(at date: Date, calendar: Calendar = .current) -> Meal? {
    let parts = calendar.dateComponents([.hour, .minute], from: date)
    let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    return meals.first { $0.contains(minute: minute) }
  }

  // Coordinates in the panel's bottom-left coordinate system, shared with pointer routing.
  func table(in width: Double, margin: Double) -> CGRect {
    let w = min(tableWidth, width - min(margin, width / 2))
    return CGRect(x: width - w - margin, y: 0, width: w, height: tableHeight)
  }
  func dish(at point: CGPoint, in rect: CGRect, meal: Meal) -> Int? {
    let dishes = meal.dishes
    guard !dishes.isEmpty, rect.contains(point), point.y >= rect.minY + rect.height * 0.44 else {
      return nil
    }
    return min(dishes.count - 1, Int((point.x - rect.minX) / rect.width * Double(dishes.count)))
  }
}
