import Foundation

enum HobbyAction: String, Codable, CaseIterable {
  case cooking, baking, flowers, herbs, fruit, painting, pottery, music, origami
}

// Only quota measurements cross the device boundary. Credentials and errors stay on the Mac.
struct CompanionUsage: Codable, Equatable {
  enum Kind: CaseIterable { case chatGPT, claudeFiveHour, claudeWeek }
  struct Window: Codable, Equatable {
    var title: String
    var usedPercent: Double
    var resetsAt: Date?
    var remainingPercent: Double { 100 - usedPercent }
    func isCurrent(at date: Date) -> Bool { resetsAt.map { $0 > date } ?? true }
    fileprivate var valid: Bool {
      !title.isEmpty && title.utf8.count <= 96 && (0...100).contains(usedPercent)
        && resetsAt?.timeIntervalSinceReferenceDate.isFinite != false
    }
  }
  var chatGPT, claude: [Window]
  var chatGPTCheckedAt, claudeCheckedAt: Date?

  func checkedAt(for kind: Kind) -> Date? {
    kind == .chatGPT ? chatGPTCheckedAt : claudeCheckedAt
  }

  func window(for kind: Kind, at date: Date) -> Window? {
    switch kind {
    case .chatGPT:
      let current = chatGPT.filter { $0.isCurrent(at: date) }
      if current.isEmpty { return chatGPT.max { ($0.resetsAt ?? .distantPast) < ($1.resetsAt ?? .distantPast) } }
      return current.max { a, b in
        if a.usedPercent != b.usedPercent { return a.usedPercent < b.usedPercent }
        return a.title != "每週" && b.title == "每週"
      }
    case .claudeFiveHour: return claude.first { $0.title == "5 小時" }
    case .claudeWeek: return claude.first { $0.title == "每週" }
    }
  }

  fileprivate var valid: Bool {
    [chatGPT, claude].allSatisfy { $0.count <= 16 && $0.allSatisfy(\.valid) }
      && [chatGPTCheckedAt, claudeCheckedAt].allSatisfy { $0?.timeIntervalSinceReferenceDate.isFinite != false }
      && (chatGPT.isEmpty || chatGPTCheckedAt != nil) && (claude.isEmpty || claudeCheckedAt != nil)
  }
}

// A user-selected file transports a read-only snapshot between devices.
struct CompanionSnapshot: Codable, Equatable {
  struct Scene: Codable, Equatable {
    enum Action: String, Codable, CaseIterable {
      case idle, walk, study, sleep, frown, angry, eat, workout, brush, washFace, shower
      case watering, lounge, levelup, sick, hobby
    }
    struct Frame: Codable, Equatable {
      var startsAt, endsAt: Date
      var action: Action
      var sprite: String
      // A renewable observation expires unless the Mac confirms it is still current.
      var renewable: Bool?
      var exercise, meal, food, juice, outfit, fabric, trim: String?
      var pin, pinColor, juiceColor: String?
      var activity: String?
      var studyMinutes, totalReps: Int?
      var setStartedAt: Date?
      var repSeconds: Double?
      var hobby: HobbyAction?
      var hobbyStartedAt: Date?
      var hobbyDuration: Double?
      var hobbyItem, tasteSymbol, tasteTitle: String?
      var tasteUntil: Date?
      func hobbyProgress(at date: Date) -> Double? {
        guard action == .hobby, let start = hobbyStartedAt, let duration = hobbyDuration, duration > 0 else { return nil }
        return min(1, max(0, date.timeIntervalSince(start) / duration))
      }
      var plant = ""
      var holiday: String?
      var snow = false
      var visitorStudying: Bool?
      var heartUntil: Date?
      var dishes: [String] = []
      func repetition(at date: Date) -> Int? {
        guard action == .workout, startsAt <= date, date < endsAt, let start = setStartedAt,
              let seconds = repSeconds, seconds.isFinite, seconds > 0, let total = totalReps, total > 0 else { return nil }
        let rep = 1 + floor(date.timeIntervalSince(start) / seconds)
        if rep >= Double(total) { return total }
        guard rep.isFinite, rep > 1 else { return 1 }
        return Int(rep)
      }
    }
    var frames: [Frame]
    static let maximumFrames = 16
    static let maximumLifetime: TimeInterval = 24 * 60 * 60

    func frame(at date: Date) -> Frame? {
      frames.first { $0.startsAt <= date && date < $0.endsAt }
    }

    var valid: Bool {
      guard (1...Self.maximumFrames).contains(frames.count),
            let first = frames.first, let last = frames.last,
            last.endsAt.timeIntervalSince(first.startsAt) <= Self.maximumLifetime else { return false }
      for (index, frame) in frames.enumerated() {
        let strings = [frame.exercise, frame.meal, frame.food, frame.juice, frame.outfit, frame.fabric,
                       frame.trim, frame.pin, frame.pinColor, frame.juiceColor, frame.holiday, frame.plant,
                       frame.sprite, frame.hobbyItem, frame.tasteSymbol, frame.tasteTitle].compactMap { $0 } + frame.dishes
        guard frame.startsAt < frame.endsAt, index == 0 || frames[index - 1].endsAt == frame.startsAt,
              frame.dishes.count <= 32, frame.repSeconds.map({ $0.isFinite && $0 > 0 }) != false,
              frame.studyMinutes.map({ $0 >= 0 }) != false, frame.totalReps.map({ $0 > 0 }) != false,
              frame.hobbyDuration.map({ $0.isFinite && $0 > 0 }) != false,
              strings.allSatisfy({ $0.utf8.count <= 256 }) else { return false }
      }
      return true
    }
  }
  struct BakeMemory: Codable, Equatable {
    let title: String
    let frame: Scene.Frame
    var stage: Int? = nil
    var thinness: Double? = nil
    var sick: Bool? = nil

    private static func displayFrame(_ observed: Scene.Frame, start: Date, end: Date) -> Scene.Frame {
      var replay = Scene.Frame(startsAt: start, endsAt: end, action: observed.action, sprite: observed.sprite)
      replay.hobby = observed.hobby
      replay.hobbyStartedAt = observed.hobbyStartedAt
      replay.hobbyDuration = observed.hobbyDuration
      replay.hobbyItem = observed.hobbyItem
      replay.outfit = observed.outfit
      replay.fabric = observed.fabric
      replay.trim = observed.trim
      replay.pin = observed.pin
      replay.pinColor = observed.pinColor
      replay.plant = observed.plant
      replay.holiday = observed.holiday
      replay.snow = observed.snow
      return replay
    }

    static func completed(title: String, observed: Scene.Frame, at end: Date,
                          stage: Int, thinness: Double, sick: Bool) -> Self? {
      guard let start = observed.hobbyStartedAt else { return nil }
      let frame = displayFrame(observed, start: start, end: end)
      let memory = Self(title: title, frame: frame, stage: stage, thinness: thinness, sick: sick)
      return memory.valid(asOf: end) ? memory : nil
    }

    func valid(asOf exported: Date) -> Bool {
      guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.utf8.count <= 256,
            frame.action == .hobby, frame.hobby == .baking, frame.sprite == "idle",
            let item = frame.hobbyItem, !item.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            let start = frame.hobbyStartedAt, start == frame.startsAt, frame.endsAt <= exported,
            let duration = frame.hobbyDuration, duration > 0, duration <= Scene.maximumLifetime,
            start.addingTimeInterval(duration).timeIntervalSince(frame.endsAt) <= 1,
            frame == Self.displayFrame(frame, start: start, end: frame.endsAt),
            stage.map({ (1...5).contains($0) }) != false, thinness.map({ (0...1).contains($0) }) != false
      else { return false }
      return Scene(frames: [frame]).valid
    }
  }
  struct Week: Codable, Equatable {
    var startsOn: String
    var minutes, tasks, sets, harvests: Int

    var valid: Bool {
      guard startsOn.count == 10, startsOn.range(of: "^[0-9]{4}-[0-9]{2}-[0-9]{2}$", options: .regularExpression) != nil,
            [minutes, tasks, sets, harvests].allSatisfy({ $0 >= 0 }) else { return false }
      let parts = startsOn.split(separator: "-").compactMap { Int($0) }
      return DateComponents(year: parts[0], month: parts[1], day: parts[2]).isValidDate(in: Calendar(identifier: .gregorian))
    }
  }
  struct Values: Codable, Equatable {
    var stage, sets, harvest: Int
    var food, mood: Int
    var week: Week? = nil
    var thinness: Double? = nil
    var sick: Bool? = nil
    var scene: Scene? = nil
    var lastBake: BakeMemory? = nil
    var usage: CompanionUsage? = nil
    var vitalityPercent: Int? {
      thinness.map { Int(((1 - $0) * 100).rounded()) }
    }
  }
  var format: String
  var updatedAt: Date
  var values: Values
  var usage: CompanionUsage? { values.usage }
  // Producer order survives clock corrections. updatedAt and scene times remain real wall time.
  var revision: Int64? = nil
  static let identifier = "StudyBuddy.snapshot.v1"

  static func compare(revision: Int64?, date: Date, to previousRevision: Int64?, at previousDate: Date) -> ComparisonResult {
    if revision != previousRevision {
      // A source upgrades once. A delayed unversioned packet cannot undo that migration.
      return (revision ?? 0) > (previousRevision ?? 0) ? .orderedDescending : .orderedAscending
    }
    if revision != nil { return .orderedSame }
    return date.compare(previousDate)
  }

  func isNewer(than previous: Self) -> Bool {
    Self.compare(revision: revision, date: updatedAt, to: previous.revision, at: previous.updatedAt) == .orderedDescending
  }

  func checked() throws -> Self {
    guard format == Self.identifier, revision.map({ $0 > 0 }) != false, (1...5).contains(values.stage),
      values.sets >= 0, values.harvest >= 0, values.week?.valid != false,
      values.thinness.map({ (0...1).contains($0) }) != false, values.scene?.valid != false,
      (0...100).contains(values.food), (0...100).contains(values.mood)
    else { throw CocoaError(.fileReadCorruptFile) }
    var snapshot = self
    if values.lastBake?.valid(asOf: updatedAt) == false {
      snapshot.values.lastBake = nil
    }
    if values.usage?.valid == false { snapshot.values.usage = nil }
    return snapshot
  }
}

extension CompanionSnapshot.Values {
  init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: CodingKeys.self)
    stage = try fields.decode(Int.self, forKey: .stage)
    sets = try fields.decode(Int.self, forKey: .sets)
    harvest = try fields.decode(Int.self, forKey: .harvest)
    food = try fields.decode(Int.self, forKey: .food)
    mood = try fields.decode(Int.self, forKey: .mood)
    week = try fields.decodeIfPresent(CompanionSnapshot.Week.self, forKey: .week)
    thinness = try fields.decodeIfPresent(Double.self, forKey: .thinness)
    sick = try fields.decodeIfPresent(Bool.self, forKey: .sick)
    scene = try fields.decodeIfPresent(CompanionSnapshot.Scene.self, forKey: .scene)
    // Replay metadata is optional. A corrupt replay must not interrupt the current scene.
    lastBake = try? fields.decode(CompanionSnapshot.BakeMemory.self, forKey: .lastBake)
    if let quota = try? fields.decode(CompanionUsage.self, forKey: .usage), quota.valid { usage = quota }
  }
}
