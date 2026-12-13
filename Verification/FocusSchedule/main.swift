import Foundation
import EventKit

let config = try JSONDecoder().decode(Config.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: dir) }
let service = RemindersService(try Buddy(config, directory: dir))
let clock = service.b.taskCompanion
let start = Calendar.current.startOfDay(for: Date()).addingTimeInterval(3600)
func check(_ ok: Bool, _ message: String) {
  precondition(ok, message)
  print("PASS", message)
}
try MainActor.assumeIsolated {
  try checkHiddenPetSchedule(config: config, directory: dir.appendingPathComponent("hidden"))
}
check(config.taskFocusMinutes == [10,20,30,40,50,60], "six visible presets")
var custom = CompanionDurationDraft(150, presets: config.taskFocusMinutes)
check(custom.choice == .custom && custom.hours == "2" && custom.minutes == "30" && custom.total == 150, "custom hours and minutes survive editing")
custom.hours = "24"
check(!custom.valid, "invalid custom duration cannot be saved")
let legacy = try JSONDecoder().decode(TaskStart.self, from: Data(#"{"date":0,"announced":false}"#.utf8))
check(legacy.focusMinutes == nil, "legacy schedules stay reminder-only")
service.addLocal("A", start: start, minutes: 150, now: start)
service.addLocal("B", start: start.addingTimeInterval(60), minutes: 10, now: start)
let items = service.localItems(in: .open)
let a = items.first { $0.title == "A" }!, b = items.first { $0.title == "B" }!
service.announceTaskStarts(at: start.addingTimeInterval(-1))
check(clock.session == nil, "no early start")
service.announceTaskStarts(at: start)
check(clock.session?.taskID == a.key && clock.session?.goalSeconds == 9000, "multi-hour schedule starts at chosen time")
let first = clock.start
_ = service.scheduleLocal(a, for: start, minutes: 20)
service.announceTaskStarts(at: start.addingTimeInterval(60))
check(clock.start == first && clock.session?.goalSeconds == 9000, "editing a consumed schedule preserves current session")
check(service.b.state.taskStarts?[b.key]?.queued == true, "overlap is explicitly queued")
clock.discard(id: a.key)
service.announceTaskStarts(at: start.addingTimeInterval(65))
check(clock.session?.taskID == b.key && clock.session?.goalSeconds == 600, "queued task starts in the same minute once the timer is free")
let restored = try Buddy(config, directory: dir)
check(restored.taskCompanion.session?.taskID == b.key && restored.state.taskStarts?[b.key]?.announced == true, "consumed schedule and timer restore together")
service.addLocal("Missed", start: start.addingTimeInterval(120), minutes: 10)
let missed = service.localItems(in: .open).first { $0.title == "Missed" }!
service.announceTaskStarts(at: start.addingTimeInterval(120))
service.announceTaskStarts(at: start.addingTimeInterval(730))
check(service.b.state.taskStarts?[missed.key]?.skipped == true && clock.session?.taskID == b.key, "overlap expiry is visible without interrupting another task")
let r = EKReminder(eventStore: service.store)
let key = service.companionID(r)
r.startDateComponents = TaskStart.components(start)
service.b.state.taskStarts?[key] = TaskStart(date: start, focusMinutes: 40)
_ = service.reconcileNativeStarts([r])
r.startDateComponents = TaskStart.components(start.addingTimeInterval(3600))
_ = service.reconcileNativeStarts([r])
check(service.b.state.taskStarts?[key]?.date == start.addingTimeInterval(3600) && service.b.state.taskStarts?[key]?.focusMinutes == 40, "external reschedule moves the timer and retains duration")
r.startDateComponents = nil
_ = service.reconcileNativeStarts([r])
check(service.b.state.taskStarts?[key] == nil && service.b.state.fed.isEmpty, "cleared schedules and automatic timers do not complete a task")

service.addLocal("Slept through this", start: start.addingTimeInterval(860), minutes: 10)
let slept = service.localItems(in: .open).first { $0.title == "Slept through this" }!
service.announceTaskStarts(at: start.addingTimeInterval(1800))
check(service.b.state.taskStarts?[slept.key]?.skipped == true && clock.session?.taskID == b.key, "a fully missed window is marked without inventing focus time")

let configURL = URL(fileURLWithPath: CommandLine.arguments[1])
let scratchConfig = dir.appendingPathComponent("migrate.json")
let defaultsObject = try JSONSerialization.jsonObject(with: Data(contentsOf: configURL)) as! [String: Any]
for previous in [[10, 20, 40], [20, 30, 40, 50, 60], [15, 25]] {
  var saved = defaultsObject
  saved.removeValue(forKey: "focusPresetVersion")
  saved["taskFocusMinutes"] = previous
  try JSONSerialization.data(withJSONObject: saved).write(to: scratchConfig)
  let migrated = try Disk.loadConfig(at: scratchConfig, defaults: configURL)
  check(migrated.taskFocusMinutes == (previous == [15, 25] ? previous : config.taskFocusMinutes), "upgrade handles previous presets " + String(describing: previous))
}
var personalized = defaultsObject
personalized["taskFocusMinutes"] = [10, 20, 40]
try JSONSerialization.data(withJSONObject: personalized).write(to: scratchConfig)
let customized = try Disk.loadConfig(at: scratchConfig, defaults: configURL)
check(customized.taskFocusMinutes == [10, 20, 40], "a user can choose an old preset list again after upgrading")

let sameTaskService = RemindersService(try Buddy(config, directory: dir.appendingPathComponent("same-task")))
sameTaskService.addLocal("Already reading", start: start, minutes: 30)
let reading = sameTaskService.localItems(in: .open)[0]
let sameClock = sameTaskService.b.taskCompanion
sameClock.begin(id: reading.key, title: reading.title, minutes: 10, now: 12, activity: .study)
sameTaskService.announceTaskStarts(at: start)
check(sameClock.start == 12 && sameClock.session?.goalSeconds == 600 && sameTaskService.b.state.taskStarts?[reading.key]?.announced == true, "an arriving schedule consumes an already active task without resetting its clock")

// Supply an actual simulator-produced file to exercise the two platforms together.
if CommandLine.arguments.count > 2 {
  let phoneFile = URL(fileURLWithPath: CommandLine.arguments[2])
  let event = try PhoneReaction.read(phoneFile)
  let mirror = dir.appendingPathComponent("reaction-test.json")
  try FileManager.default.copyItem(at: phoneFile, to: mirror)
  let suite = UUID().uuidString
  let defaults = UserDefaults(suiteName: suite)!
  defer { defaults.removePersistentDomain(forName: suite) }
  let link = PhoneLink(defaults: defaults, usb: USBSceneShare(folder: dir, device: nil))
  let buddy = service.b
  func waitFor(_ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(3)
    while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    return condition()
  }
  link.setReactionFile(mirror, buddy: buddy)
  check(waitFor { buddy.phoneReaction == event }, "Mac reader accepted the iOS shortcut's exact event")
  check(buddy.displayedAction(at: event.occurred) == "angry" && buddy.displayedAction(at: event.softens) == "frown", "Mac renders both phone expressions")
  check(buddy.displayedAction(at: event.ends) == buddy.action && clock.session?.taskID == b.key && buddy.state.fed.isEmpty, "expiry restores the desktop animation and leaves the running timer and rewards intact")
  try Data("malformed".utf8).write(to: mirror, options: .atomic)
  link.pollReaction(buddy)
  check(waitFor { link.reactionIssue != nil } && buddy.phoneReaction == event, "a partial update keeps the latest valid expression")
  let stale = PhoneReaction(at: event.occurred.addingTimeInterval(-10), angrySeconds: 5, tiredSeconds: 5)
  try JSONEncoder().encode(stale).write(to: mirror, options: .atomic)
  link.pollReaction(buddy)
  check(waitFor { link.reactionIssue == nil } && buddy.phoneReaction == event, "Mac ignores an older iOS event")
  link.setReactionFile(nil, buddy: buddy)
  check(buddy.phoneReaction == nil && PhoneLink(defaults: defaults, usb: USBSceneShare(folder: dir, device: nil)).reactionFile == nil, "disconnect clears the visible face and saved link")
}
