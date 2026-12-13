import Foundation
import EventKit

// The visible order is separate from revision history, which can also contain removed items.
struct MuseCachedList: Codable, Equatable {
  let path: String
  let ids: [UUID]
  var modified: Date?

  func items(in state: PetState) -> [MusePlan.Item] {
    let history = state.museHistory?[path]
    return ids.compactMap { history?[$0.uuidString] }
  }
}

struct MusePlan: Decodable {
  struct Item: Codable, Equatable, Identifiable {
    let id: UUID
    let revision: Int
    let title: String
    let due: String?
    let completed: Bool
  }
  let format: String
  let tasks: [Item]

  static func read(_ data: Data) throws -> Self {
    guard data.count <= 1_000_000 else { throw CocoaError(.fileReadTooLarge) }
    let plan = try JSONDecoder().decode(Self.self, from: data)
    guard plan.format == "StudyBuddy.Muse.v1", plan.tasks.count <= 500,
      Set(plan.tasks.map(\.id)).count == plan.tasks.count, plan.tasks.allSatisfy({
        $0.revision > 0 && !$0.title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
          && ($0.due == nil || components($0.due) != nil)
      }) else { throw CocoaError(.fileReadCorruptFile) }
    return plan
  }

  static func components(_ due: String?) -> DateComponents? {
    guard let due, due.count == 10, due.range(of: "^[0-9]{4}-[0-9]{2}-[0-9]{2}$", options: .regularExpression) != nil else { return nil }
    let parts = due.split(separator:"-").compactMap { Int($0) }
    let cal = Calendar(identifier:.gregorian)
    let comps = DateComponents(year:parts[0],month:parts[1],day:parts[2])
    guard comps.isValidDate(in:cal) else { return nil }
    return comps
  }
  static func marker(_ item: Item) -> URL {
    URL(string:"studybuddy-muse://task/" + item.id.uuidString + "?rev=" + String(item.revision))!
  }
  static func identity(_ url: URL?) -> (id: UUID, revision: Int)? {
    guard let url, url.scheme == "studybuddy-muse", url.host == "task",
      let id = UUID(uuidString:String(url.path.dropFirst())),
      let value = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems?.first(where: { $0.name == "rev" })?.value,
      let rev = Int(value), rev > 0 else { return nil }
    return (id, rev)
  }
  func changes(in reminders: [EKReminder]) throws -> [(item: Item, existing: EKReminder?)] {
    var existing: [UUID:(Int,EKReminder)] = [:]
    let incoming = Set(tasks.map(\.id))
    for r in reminders {
      if let key = Self.identity(r.url), incoming.contains(key.id) {
        guard existing[key.id] == nil else { throw NSError(domain:"StudyBuddy",code:2,userInfo:[
          NSLocalizedDescriptionKey:"清單裡有兩筆相同的 Muse 識別碼，請先確認重複項目。"]) }
        existing[key.id] = (key.revision, r)
      }
    }
    return tasks.compactMap { item in
      if let previous = existing[item.id], previous.0 >= item.revision { return nil }
      return (item, existing[item.id]?.1)
    }
  }
}

extension MusePlan {
  static func rewardKey(_ id: UUID) -> String { "muse:" + id.uuidString }

  // Track the last accepted revision even if a later export omits this item.
  func observe(state: inout PetState, source: String, now: Date = Date()) -> (visible: [Item], rewards: [Item]) {
    var previous = (state.museHistory ?? [:])[source] ?? [:]
    let firstRead = (state.museHistory ?? [:])[source] == nil
    var dates = state.museCompletedAt?[source] ?? [:]
    var visible: [Item] = []
    var rewards: [Item] = []
    for item in tasks {
      let key = item.id.uuidString
      let known = previous[key]
      if let known, known.revision >= item.revision {
        visible.append(known)
        continue
      }
      visible.append(item)
      previous[key] = item
      if !item.completed {
        dates.removeValue(forKey: key)
      } else if !firstRead && known?.completed != true {
        // The export has no completion timestamp. Record the first accepted transition.
        dates[key] = now
      }
      if item.completed && state.fed.insert(Self.rewardKey(item.id)).inserted && !firstRead {
        rewards.append(item)
      }
    }
    if state.museHistory == nil { state.museHistory = [:] }
    state.museHistory?[source] = previous
    if state.museCompletedAt == nil { state.museCompletedAt = [:] }
    state.museCompletedAt?[source] = dates
    return (visible, rewards)
  }
}

enum TaskScope {
  case today, open, completed

  func items(in tasks: [MusePlan.Item], today: Date, completedAt: [String: Date] = [:], starts: [String: TaskStart] = [:]) -> [MusePlan.Item] {
    let calendar = Calendar(identifier: .gregorian)
    return tasks.filter { item in
      switch self {
      case .open: return !item.completed
      case .completed: return item.completed
      case .today:
        if item.completed {
          return completedAt[item.id.uuidString].map { calendar.isDate($0, inSameDayAs: today) } ?? false
        }
        if let start = starts[MusePlan.rewardKey(item.id)]?.date {
          return calendar.startOfDay(for: start) <= calendar.startOfDay(for: today)
        }
        guard let parts = MusePlan.components(item.due), let due = calendar.date(from: parts) else { return false }
        return due <= today
      }
    }.sorted {
      if $0.completed != $1.completed { return !$0.completed }
      if self != .completed && !starts.isEmpty {
        let left = starts[MusePlan.rewardKey($0.id)]?.date ?? MusePlan.components($0.due).flatMap { calendar.date(from: $0) } ?? .distantFuture
        let right = starts[MusePlan.rewardKey($1.id)]?.date ?? MusePlan.components($1.due).flatMap { calendar.date(from: $0) } ?? .distantFuture
        if left != right { return left < right }
      }
      if $0.due != $1.due {
        guard let left = $0.due else { return false }
        guard let right = $1.due else { return true }
        return self == .completed ? left > right : left < right
      }
      return ($0.title, $0.id.uuidString) < ($1.title, $1.id.uuidString)
    }
  }
}
