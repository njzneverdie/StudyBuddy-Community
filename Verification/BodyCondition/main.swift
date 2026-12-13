import Foundation

let defaults = URL(fileURLWithPath: CommandLine.arguments[1])
var config = try JSONDecoder().decode(Config.self, from: Data(contentsOf: defaults))
config.restDays = []
let calendar = Calendar.current
let start = calendar.date(from: DateComponents(year: 2026, month: 10, day: 28, hour: config.sleepEnd))!
func boundary(_ days: Int) -> Date { calendar.date(byAdding: .day, value: days, to: start)! }
func near(_ x: Double, _ y: Double) -> Bool { abs(x - y) < 1e-9 }
var checked = 0
func check(_ success: Bool, _ message: String) {
  precondition(success, message)
  checked += 1
  print("PASS " + message)
}
func advance(_ state: inout PetState, to date: Date, activity: Activity? = nil) {
  StatEngine.advance(&state, until: date, activity: activity, config: config)
}
let settings = config.bodyCondition
let dayLoss = settings.lossPerInactiveDay
var state = PetState(config, now: start.addingTimeInterval(7200))
advance(&state, to: boundary(1))
check(state.thinness == 0 && state.misses == 0, "partial installation day exempt")
advance(&state, to: boundary(2))
check(near(state.thinness, dayLoss) && state.stage(config) == 1, "first full day visible even at minimum XP")
check(state.bodyConditionLabel(config) == settings.mildLabel, "first loss gets its own body label")
advance(&state, to: boundary(3))
check(state.sick && near(state.thinness, 2 * dayLoss), "illness coexists with progressive thinness")
let serial = state
let beforeRecovery = state.thinness
advance(&state, to: boundary(3).addingTimeInterval(1800), activity: .study)
check(near(state.thinness, beforeRecovery - 30 * settings.recoveryPerStudyMinute), "continuous recovery while sick and low on food")
let afterStudy = state.thinness
advance(&state, to: boundary(4))
check(near(state.thinness, afterStudy) && state.sick, "partial productivity protects body without satisfying illness goal")
state.creditBodyTask(on: boundary(4).addingTimeInterval(1), config: config)
let afterTask = state.thinness
check(near(afterStudy - afterTask, settings.recoveryPerTask), "one completed life task restores configurable amount")
advance(&state, to: boundary(5))
check(near(state.thinness, afterTask), "credited task day not charged even if task later removed")
config.restDays = [calendar.component(.weekday, from: boundary(5))]
advance(&state, to: boundary(6))
check(near(state.thinness, afterTask), "inactive rest day exempt")
config.restDays = []
let stamp = state.last
advance(&state, to: stamp.addingTimeInterval(60), activity: .idle)
advance(&state, to: stamp.addingTimeInterval(120), activity: .distraction)
check(near(state.thinness, afterTask), "short idle and distraction intervals do not charge the body")
var single = serial
var restarted = try JSONDecoder().decode(PetState.self, from: JSONEncoder().encode(serial))
advance(&single, to: boundary(8))
for offset in 4...8 { advance(&restarted, to: boundary(offset)) }
advance(&restarted, to: boundary(8))
check(near(single.thinness, restarted.thinness) && near(single.thinness, 7 * dayLoss), "long offline interval equals repeated daily settlements including DST")
advance(&single, to: boundary(40))
check(single.thinness == 1 && single.vitality == 0 && single.bodyConditionLabel(config) == settings.severeLabel, "long absence capped at weakest living condition")
advance(&single, to: single.last.addingTimeInterval(60 * ceil(1 / settings.recoveryPerStudyMinute)), activity: .study)
check(single.thinness == 0 && single.bodyConditionLabel(config) == settings.healthyLabel, "sustained study can fully restore vitality")

let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: root) }
let configURL = root.appendingPathComponent("config.json")
var oldConfig = try JSONSerialization.jsonObject(with: Data(contentsOf: defaults)) as! [String: Any]
oldConfig.removeValue(forKey: "bodyCondition")
oldConfig["goal"] = 37
try JSONSerialization.data(withJSONObject: oldConfig).write(to: configURL)
let upgraded = try Disk.loadConfig(at: configURL, defaults: defaults)
check(upgraded.goal == 37 && upgraded.bodyCondition.lossPerInactiveDay == dayLoss, "older customized config is upgraded without replacing preferences")
var oldState = try JSONSerialization.jsonObject(with: JSONEncoder().encode(serial)) as! [String: Any]
oldState.removeValue(forKey: "bodyCondition")
var migrated = try JSONDecoder().decode(PetState.self, from: JSONSerialization.data(withJSONObject: oldState))
advance(&migrated, to: boundary(40))
check(migrated.thinness == 0 && migrated.sick, "upgrade starts at healthy body and preserves legacy illness rules")
migrated.bodyCondition?.thinness = dayLoss
migrated.creditBodyTask(on: boundary(39), config: config)
check(migrated.thinness == dayLoss, "backfilled pre-upgrade completions do not change new body history")
advance(&migrated, to: boundary(41))
check(near(migrated.thinness, dayLoss), "first partial upgrade day exempt")
advance(&migrated, to: boundary(42))
check(near(migrated.thinness, 2 * dayLoss), "first completed post-upgrade day is settled")
migrated.resetPet(config, now: boundary(42))
check(migrated.thinness == 0 && migrated.partialFirst, "reset starts a fresh body")

let buddy = try Buddy(config, directory: root)
buddy.state.bodyCondition?.thinness = 0.5
let now = Date().addingTimeInterval(1)
let item = LocalTodo(id: UUID(), title: "Fixture", created: now)
buddy.state.localTodos = [item]
let tasks = RemindersService(buddy)
tasks.toggleLocal(item, now: now)
tasks.toggleLocal(item, now: now)
tasks.toggleLocal(item, now: now)
check(near(buddy.state.thinness, 0.5 - settings.recoveryPerTask), "rechecking the same local task only restores once")
let saved = try JSONDecoder().decode(PetState.self, from: Data(contentsOf: buddy.stateURL))
check(near(saved.thinness, buddy.state.thinness), "accepted completion persists the body in state.json")
print("\(checked) body condition checks passed")
