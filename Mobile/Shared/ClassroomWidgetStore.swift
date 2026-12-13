import Foundation
import WidgetKit

struct ClassroomWidgetRoute {
  let code: String?

  init?(_ url: URL) {
    guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
          parts.scheme?.lowercased() == "studybuddy-pocket", parts.host?.lowercased() == "classroom",
          parts.path.isEmpty || parts.path == "/", parts.user == nil, parts.password == nil,
          parts.port == nil, parts.fragment == nil else { return nil }
    if let query = parts.queryItems, !query.isEmpty {
      guard query.count == 1, query[0].name == "code", let value = query[0].value,
            let code = ClassroomCode.normalized(value) else { return nil }
      self.code = code
    } else { code = nil }
  }
}

// Store only the fields the widget displays, plus the read-only room address.
struct ClassroomWidgetDesk: Identifiable, Codable, Equatable {
  let id: UUID
  let name: String
  let isAway: Bool
  let look: ClassroomLook?

  init(id: UUID, name: String, isAway: Bool, look: ClassroomLook?) {
    self.id = id
    self.name = name
    self.isAway = isAway
    self.look = look
  }

  init(_ seat: ClassroomSeat) {
    id = seat.id
    name = seat.name
    isAway = seat.isAway
    look = seat.profile?.look
  }
}

struct ClassroomWidgetRoster: Codable, Equatable {
  let generation: UUID
  let desks: [ClassroomWidgetDesk]
  let updatedAt: Date
  var closed = false

  func studyingPeers(excluding memberID: UUID) -> Int {
    desks.filter { $0.id != memberID && !$0.isAway }.count
  }

  func isNewer(than other: Self) -> Bool {
    generation == other.generation && updatedAt > other.updatedAt
  }
}

struct ClassroomWidgetRoom: Codable, Equatable {
  let address: ClassroomAddress
  let memberID: UUID
  let roster: ClassroomWidgetRoster
}

enum ClassroomWidgetStore {
  static let kind = "StudyBuddyClassroom"
  static let deepLink = URL(string: "studybuddy-pocket://classroom")!
  private static let membershipKey = "studybuddy.classroom.widget.room.v1"
  private static let observationKey = "studybuddy.classroom.widget.observation.v1"
  // Keep each process’s observations independent when a timeline and a shortcut finish together.
  private static let shortcutKey = "studybuddy.classroom.widget.shortcut.v1"

  private static func read<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
    #if STUDYBUDDY_PERSONAL
    let data = PocketKeychain.data(for: key)
    #else
    let data = PhoneStore.defaults.data(forKey: key)
    #endif
    return data.flatMap { try? JSONDecoder().decode(type, from: $0) }
  }

  static var room: ClassroomWidgetRoom? { read(ClassroomWidgetRoom.self, membershipKey) }

  static func newest(_ room: ClassroomWidgetRoom) -> ClassroomWidgetRoster {
    var result = room.roster
    for key in [observationKey, shortcutKey] {
      if let observation = read(ClassroomWidgetRoster.self, key), observation.isNewer(than: result) {
        result = observation
      }
    }
    return result
  }

  // The app owns membership; the extension never restores, changes, or removes a seat.
  static func update(address: ClassroomAddress, memberID: UUID, seats: [ClassroomSeat], at date: Date = Date()) {
    let prior = room.flatMap { $0.address == address && $0.memberID == memberID ? $0 : nil }
    let generation = prior?.roster.generation ?? UUID()
    let roster = ClassroomWidgetRoster(generation: generation, desks: seats.map(ClassroomWidgetDesk.init), updatedAt: date)
    let next = ClassroomWidgetRoom(address: address, memberID: memberID, roster: roster)
    let interval = TimeInterval(ClassroomRules.shared.awayAfterSeconds)
    if let prior {
      let visible = newest(prior)
      if !visible.closed, visible.desks == roster.desks, date >= visible.updatedAt,
         date.timeIntervalSince(visible.updatedAt) < interval { return }
    }
    do {
      try PhoneStore.put(JSONEncoder().encode(next), for: membershipKey)
      reload()
    } catch {
      // The next confirmed foreground heartbeat can retry after device unlock.
    }
  }

  static func clear() {
    // Delete even when a locked keychain item could not be read.
    let hadRoom = room != nil
    try? PhoneStore.put(nil, for: membershipKey)
    try? PhoneStore.put(nil, for: observationKey)
    try? PhoneStore.put(nil, for: shortcutKey)
    if hadRoom { reload() }
  }

  private static func reload() {
    WidgetCenter.shared.reloadTimelines(ofKind: kind)
    WidgetCenter.shared.reloadTimelines(ofKind: PhoneStore.widget)
  }

  @discardableResult
  static func saveObservation(_ value: ClassroomWidgetRoster, fromShortcut: Bool = false) -> Bool {
    guard let room else { return false }
    let visible = newest(room)
    guard value.isNewer(than: visible) else { return false }
    let key = fromShortcut ? shortcutKey : observationKey
    // Explicit events must extend the freshness deadline even if the seats are identical.
    // A timeline provider already has a completion to deliver and must not schedule itself.
    do {
      try PhoneStore.put(JSONEncoder().encode(value), for: key)
      if fromShortcut { reload() }
      return true
    } catch { return false }
  }

  enum RefreshResult { case confirmed, offline, noRoom, superseded }

  @MainActor static func refresh(fromShortcut: Bool = false) async -> RefreshResult {
    guard let prior = room else { return .noRoom }
    let started = Date()
    let query = ClassroomRequest(code: prior.address.code, memberID: UUID(), credential: "", name: nil,
                                 action: .watch, sequence: 0)
    do {
      let response = try await withThrowingTaskGroup(of: ClassroomResponse.self) { group in
        group.addTask { try await ClassroomTransport().send(query, to: prior.address) }
        group.addTask {
          try await Task.sleep(for: .seconds(ClassroomRules.shared.directoryRequestSeconds))
          throw URLError(.timedOut)
        }
        defer { group.cancelAll() }
        guard let first = try await group.next() else { throw URLError(.cancelled) }
        return first
      }
      guard room?.roster.generation == prior.roster.generation else { return .superseded }
      let closed = response.error == "invalidRoom"
      guard response.error == nil || closed else { return .offline }
      let snapshot = ClassroomWidgetRoster(generation: prior.roster.generation, desks: response.seats.map(ClassroomWidgetDesk.init),
                                           updatedAt: started, closed: closed)
      guard let current = room, snapshot.isNewer(than: newest(current)) else { return .superseded }
      return saveObservation(snapshot, fromShortcut: fromShortcut) ? .confirmed : .offline
    } catch {
      return room?.roster.generation == prior.roster.generation ? .offline : .superseded
    }
  }
}
