import Foundation

struct DayCount: Codable, Equatable {
  var due = 0
  var done = 0

  func requiredCompletions(_ config: Config) -> Int {
    max(1, Int(ceil((Double(due) * config.taskRatio).nextDown)))
  }

  static func record(due: Date?, completed: Date?, config: Config, in counts: inout [Date: DayCount]) {
    let calendar = Calendar.current
    if let due { counts[calendar.startOfDay(for: due), default: DayCount()].due += 1 }
    if let completed {
      let day = calendar.startOfDay(for: StatEngine.day(completed, config))
      counts[day, default: DayCount()].done += 1
    }
  }
}

enum Activity: String {
  case study = "唸書"
  case neutral = "中性"
  case distraction = "分心"
  case idle = "離開"
}

struct LocalTodo: Codable, Identifiable {
  let id: UUID
  let title: String
  let created: Date
  var completedAt: Date?
  var key: String { "local:" + id.uuidString }
}

struct PetState: Codable {
  var food, mood, xp, studyMinutes: Double
  struct BodyCondition: Codable {
    let trackedSince: Date
    var thinness: Double = 0
    var lastTaskDay: Date?
  }
  var bodyCondition: BodyCondition?
  var hobbyBag, studyHobbyBag, recentHobbies: [HobbyAction]?
  var pendingTaste: TasteInvitation?
  var tomorrowNote: TomorrowNote?
  var lastBake: CompanionSnapshot.BakeMemory?
  var last: Date
  var day: Date
  var sick = false
  var partialFirst = true
  var counts: [Date: DayCount] = [:]
  var lastDinner: Date? // Read older saves when checking the dinner reward.
  var dailyLook, gymLook: String?
  var notes: [LifeNote]?
  var blanketNight: Int?
  var dreamToldNight: Int?
  var paintingAlbum: [SessionPainting]?
  var unwrappedPainting: UUID?
  var plannedSession: PlannedSession?
  var taskStarts: [String: TaskStart]?
  var localTodos: [LocalTodo]?
  var recapDays: [Int: RecapDay]?
  var lastMuseList: MuseCachedList?
  var museRemovedByList: [String: Set<UUID>]?
  var museRemovedByFile: [String: Set<UUID>]?
  var museCountSource: String?
  var museCompletedAt: [String: [String: Date]]?
  var museHistory: [String: [String: MusePlan.Item]]?
  var basket: Int?
  var lastJuiceName: String?
  var lastLoungeWeekend: Date?
  var lastWashDays: [String: Date]?
  var showerDueSince: Date?
  var lastMeals: [String:Date]?
  var gardenVisits: Int?
  var completedSets: Int?
  var misses = 0
  var successes = 0
  var fed = Set<String>()
  var knownLists = Set<String>()
  init(_ c: Config, now: Date) {
    bodyCondition = BodyCondition(trackedSince: now)
    food = c.initialSatiety
    mood = c.initialMood
    xp = 0
    studyMinutes = 0
    last = now
    day = StatEngine.day(now, c)
  }

  var thinness: Double { min(1, max(0, bodyCondition?.thinness ?? 0)) }
  var vitality: Double { 1 - thinness }

  func bodyConditionLabel(_ config: Config) -> String {
    let settings = config.bodyCondition
    if thinness >= settings.severeThreshold { return settings.severeLabel }
    if thinness >= settings.moderateThreshold { return settings.moderateLabel }
    return thinness > 0 ? settings.mildLabel : settings.healthyLabel
  }

  mutating func beginBodyTracking(at date: Date) {
    if bodyCondition == nil { bodyCondition = BodyCondition(trackedSince: date) }
  }

  mutating func recoverBody(by amount: Double) {
    let remaining = thinness - amount
    bodyCondition?.thinness = remaining < 1e-12 ? 0 : remaining
  }

  mutating func creditBodyTask(on date: Date, config: Config) {
    guard let condition = bodyCondition, date >= condition.trackedSince else { return }
    let completionDay = StatEngine.day(date, config)
    bodyCondition?.lastTaskDay = max(condition.lastTaskDay ?? completionDay, completionDay)
    recoverBody(by: config.bodyCondition.recoveryPerTask)
  }
  mutating func resetPet(_ config: Config, now: Date) {
    var fresh = PetState(config, now: now)
    fresh.tomorrowNote = tomorrowNote
    fresh.paintingAlbum = paintingAlbum
    fresh.unwrappedPainting = unwrappedPainting
    fresh.localTodos = localTodos
    fresh.taskStarts = taskStarts
    fresh.knownLists = knownLists
    fresh.fed = fed
    fresh.museRemovedByList = museRemovedByList
    fresh.museRemovedByFile = museRemovedByFile
    fresh.museHistory = museHistory
    fresh.lastMuseList = lastMuseList
    fresh.museCompletedAt = museCompletedAt
    self = fresh
  }

  func taskCounts(on day: Date, config: Config) -> DayCount {
    let cal = Calendar.current
    var count = counts[cal.startOfDay(for: day)] ?? DayCount()
    for item in localTodos ?? [] {
      if cal.isDate(taskStarts?[item.key]?.date ?? item.created, inSameDayAs: day) { count.due += 1 }
      if let completed = item.completedAt, cal.isDate(StatEngine.day(completed, config), inSameDayAs: day) { count.done += 1 }
    }
    return count
  }

  func stage(_ c: Config) -> Int { max(1, c.stages.filter { xp >= $0 }.count) }
  func physique(_ c: Config) -> Double {
    let level = stage(c)
    guard level < c.stages.count else { return Double(level) }
    let low = c.stages[level - 1]
    return Double(level) + max(0, (xp - low) / (c.stages[level] - low))
  }
  func label(_ c: Config) -> String {
    if sick { return "生病" }
    if food < c.weak { return "虛弱" }
    if mood < c.low { return "心情低迷" }
    if mood < c.bored { return "無聊" }
    return food >= c.vigorous && mood >= c.vigorous ? "精神飽滿" : "普通"
  }
}
