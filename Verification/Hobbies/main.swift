import AppKit
import Foundation

var passes = 0
func check(_ value: Bool, _ message: String) {
  precondition(value, message)
  passes += 1
  print("PASS " + message)
}
let configFile = URL(fileURLWithPath: CommandLine.arguments[1])
var config = try JSONDecoder().decode(Config.self, from: Data(contentsOf: configFile))
check(config.hobbies.valid && Set(config.hobbies.activities.map(\.action)) == Set(HobbyAction.allCases),
      "all nine configured hobbies have a label, a duration and items")
let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: root) }
let oldFile = root.appendingPathComponent("config.json")
var old = try JSONSerialization.jsonObject(with: Data(contentsOf: configFile)) as! [String: Any]
old.removeValue(forKey: "hobbies")
old["goal"] = 27
try JSONSerialization.data(withJSONObject: old).write(to: oldFile)
let migrated = try Disk.loadConfig(at: oldFile, defaults: configFile)
check(migrated.goal == 27 && migrated.hobbies.activities.count == config.hobbies.activities.count,
      "upgrading an existing config adds hobbies while retaining other preferences")
let realMeals = config.dailyLife.meals
config.dailyLife.meals = []
let pet = try Buddy(config, directory: root)
pet.offline = false
let allHobbies = pet.c.hobbies
var limited = try JSONSerialization.jsonObject(with: JSONEncoder().encode(allHobbies)) as! [String: Any]
limited["activities"] = (limited["activities"] as! [[String: Any]]).filter { $0["action"] as? String != "music" }
pet.c.hobbies = try JSONDecoder().decode(HobbySettings.self, from: JSONSerialization.data(withJSONObject: limited))
pet.requestHobby(.music, visible: true)
check(pet.hobby == nil && pet.queuedHobby == nil, "an unconfigured deep-linked hobby is not queued forever")
pet.c.hobbies = allHobbies
var now = Date()
var tick = pet.uptime
func advance(_ duration: TimeInterval) {
  let step = config.companion.clockSeconds
  var left = duration
  while left > 0 {
    let delta = min(step, left)
    now.addTimeInterval(delta)
    tick += delta
    pet.updateHobby(now: now, tick: tick, visible: true)
    left -= delta
  }
}
func start(_ action: HobbyAction) {
  precondition(pet.startHobby(action, now: now, visible: true, tick: tick))
}
start(.pottery)
let active = pet.phoneScene(at: now).frames[0]
check(pet.action == "hobby" && active.action == .hobby && active.hobby == .pottery
      && active.sprite == "idle" && active.hobbyProgress(at: now) == 0, "desktop and snapshot carry the same live hobby")
if CommandLine.arguments.count > 2 {
  let defaultsKey = "StudyBuddy.HobbyScene." + UUID().uuidString
  let preferences = UserDefaults(suiteName: defaultsKey)!
  defer { preferences.removePersistentDomain(forName: defaultsKey) }
  let writer = PhoneLink(defaults: preferences, usb: USBSceneShare(folder: root, device: nil))
  let url = URL(fileURLWithPath: CommandLine.arguments[2])
  writer.connect(url, buddy: pet)
  let deadline = Date().addingTimeInterval(4)
  while writer.lastWritten == nil && writer.issue == nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
  check(writer.lastWritten != nil, "production PhoneLink exported this actual pottery scene")
}
let duration = pet.hobby!.duration
advance(duration)
check(pet.hobby == nil && pet.tasteInvitation == nil && pet.state.notes?.count == 1,
      "finishing pottery records the craft without producing food")
start(.cooking)
advance(config.companion.clockSeconds)
pet.activity = .study
pet.updateHobby(now: now, tick: tick, visible: true)
check(pet.hobby == nil && pet.tasteInvitation == nil, "study taking over cancels unfinished cooking without a dish")
pet.requestHobby(.baking, now: now, visible: true, tick: tick)
check(pet.hobby?.action == .baking && pet.hobby?.isPreview == true && pet.activity == .study,
      "an explicit baking preview starts immediately during ordinary study without changing the classification")
advance(config.companion.clockSeconds)
check(pet.hobby?.action == .baking && pet.action == "hobby", "the next study tick keeps an explicit preview on screen")
let firstStart = pet.hobby?.startedAt
pet.requestHobby(.baking, now: now, visible: true, tick: tick)
check(pet.hobby?.startedAt == firstStart, "repeating the same preview never restarts the timer")
pet.wateringSince = now
pet.updateHobby(now: now, tick: tick, visible: true)
check(pet.hobby == nil && pet.queuedHobby == .baking && pet.tasteInvitation == nil,
      "a brief watering interruption retains the manual request without finishing food")
pet.wateringSince = nil
advance(config.companion.clockSeconds)
check(pet.hobby?.action == .baking && pet.hobby?.startedAt == now && pet.queuedHobby == nil,
      "the preview restarts a full round when watering ends")
pet.cancelHobby()
pet.activity = .idle
pet.requestHobby(.baking, now: now, visible: true, tick: tick)
advance(config.companion.clockSeconds)
check(pet.action == "hobby" && pet.activity == .idle, "an explicit preview in an awake idle session does not create focus credit")
pet.displayPaused = true
pet.updateHobby(now: now, tick: tick, visible: true)
check(pet.hobby == nil && pet.tasteInvitation == nil && pet.state.lastBake == nil,
      "screen sleep cancels a manual preview without producing food or a keepsake")
pet.displayPaused = false
pet.activity = .study
let bagSize = config.hobbies.studyActions.count
var quiet: [HobbyAction] = []
for _ in 0..<(bagSize * 2) {
  pet.nextHobbyAt = now
  pet.updateHobby(now: now, tick: tick, visible: true)
  guard let session = pet.hobby else { fatalError("study hobbies must rotate") }
  quiet.append(session.action)
  pet.cancelHobby()
}
check(Set(quiet.prefix(bagSize)).count == bagSize && Set(quiet.suffix(bagSize)).count == bagSize
      && Set(quiet) == Set(config.hobbies.studyActions), "two study shuffle bags rotate every quiet hobby without starting spontaneous cooking")
start(.painting)
let streak = pet.uptime - config.companion.focusSeconds
_ = pet.focus.update(studying: true, now: streak, settings: config.companion)
pet.updateHobby(now: now, tick: tick, visible: true)
check(pet.activeSet && pet.hobby == nil && pet.focus.start == streak, "a real workout interrupts art without resetting the focus streak")
pet.focus = FocusSet()
start(.origami)
pet.taskCompanion.begin(id: "fixture", title: "Private task", minutes: 10, now: tick, activity: .study)
pet.updateHobby(now: now, tick: tick, visible: true)
check(pet.hobby == nil, "a named companion session immediately preempts quiet hobbies")
pet.requestHobby(.baking, now: now, visible: true, tick: tick)
check(pet.hobby == nil && pet.queuedHobby == .baking && pet.bubble == config.hobbies.queuedMessage,
      "a named session queues an explicit request with a visible explanation")
pet.taskCompanion.discard(id: "fixture")
pet.updateHobby(now: now, tick: tick, visible: true)
check(pet.hobby?.action == .baking && pet.queuedHobby == nil, "the queued preview starts after the named session without waiting to leave study")
let xp = pet.state.xp, fed = pet.state.fed, todos = pet.state.localTodos?.count
advance(pet.hobby!.duration)
let invitation = pet.tasteInvitation!
let firstBake = pet.state.lastBake!
let archived = firstBake.frame
check(firstBake.title == invitation.title && archived.hobby == .baking && archived.hobbyItem == invitation.symbol
      && archived.endsAt == now && archived.startsAt == archived.hobbyStartedAt && firstBake.stage == pet.state.stage(config),
      "completed baking remembers the actual pastry, pose, and start and completion times")
let optedOut = pet.phoneValues(shareWeek: false, on: now)
check(optedOut.week == nil && optedOut.lastBake == firstBake && archived.studyMinutes == nil && archived.activity == nil
      && archived.tasteUntil == nil, "the keepsake contains no study totals, activity record or live invitation")
let eligibleSnapshot = CompanionSnapshot(format: CompanionSnapshot.identifier, updatedAt: now, values: optedOut)
check((try? JSONDecoder().decode(CompanionSnapshot.self, from: JSONEncoder().encode(eligibleSnapshot)).checked())?.values.lastBake == firstBake,
      "the completed memory round-trips through the validated phone snapshot")
check(!firstBake.valid(asOf: archived.startsAt), "a memory cannot report a future completion")
var wrongAction = archived
wrongAction.hobby = .cooking
let wrong = CompanionSnapshot.BakeMemory(title: firstBake.title, frame: wrongAction)
let oversized = CompanionSnapshot.BakeMemory(title: String(repeating: "A", count: 257), frame: archived)
check(!wrong.valid(asOf: now) && !oversized.valid(asOf: now), "foreign actions and oversized memory titles are rejected")
var privateFrame = archived
privateFrame.visitorStudying = true
privateFrame.studyMinutes = 123
privateFrame.meal = "private"
privateFrame.dishes = ["private"]
privateFrame.heartUntil = now
privateFrame.outfit = "knit"
privateFrame.plant = "🌿"
privateFrame.holiday = "🎄"
let filtered = CompanionSnapshot.BakeMemory.completed(title: firstBake.title, observed: privateFrame, at: now,
    stage: pet.state.stage(config), thinness: 0, sick: false)!
check(filtered.frame.visitorStudying == nil && filtered.frame.studyMinutes == nil && filtered.frame.meal == nil
      && filtered.frame.dishes.isEmpty && filtered.frame.heartUntil == nil && filtered.frame.outfit == "knit"
      && filtered.frame.plant == "🌿" && filtered.frame.holiday == "🎄", "only replay appearance, baking and scenery are retained")
var injected = filtered.frame
injected.visitorStudying = true
check(!CompanionSnapshot.BakeMemory(title: firstBake.title, frame: injected).valid(asOf: now),
      "a replay containing unapproved live metadata fails archive validation")
let dishSnapshot = pet.phoneScene(at: now).frames[0]
check(dishSnapshot.tasteSymbol == invitation.symbol && dishSnapshot.tasteTitle == invitation.title
      && dishSnapshot.tasteUntil == invitation.expiresAt, "the phone sees the same finished dish and bounded invitation")
check(pet.respondToTaste(invitation.id, accept: true, now: now) && !pet.respondToTaste(invitation.id, accept: true, now: now)
      && pet.bubble == config.hobbies.acceptedMessage, "one taste acceptance gives one reply")
check(pet.state.fed == fed && pet.state.xp == xp && pet.state.localTodos?.count == todos, "tasting never adds a task or productivity credit")
pet.activity = .neutral
start(.cooking); advance(pet.hobby!.duration)
let pending = pet.tasteInvitation!
let restored = try Buddy(config, directory: root)
check(restored.state.lastBake == firstBake, "relaunch and later non-baking hobbies preserve the latest bake")
check(restored.tasteInvitation?.id == pending.id && restored.state.recentHobbies == pet.state.recentHobbies,
      "unfinished invitations and recent hobby choices survive a restart")
check(pet.respondToTaste(pending.id, accept: false, now: now) && pet.bubble == config.hobbies.declinedMessage, "declining plays its own short reply")
start(.cooking); advance(pet.hobby!.duration)
let expired = pet.tasteInvitation!
check(!pet.respondToTaste(expired.id, accept: true, now: expired.expiresAt) && pet.tasteInvitation == nil,
      "an expired offer cannot be accepted")
check(pet.state.lastBake == firstBake, "tasting, declining and expiry do not clear the keepsake")
start(.baking)
advance(pet.hobby!.duration)
let newestBake = pet.state.lastBake!
check(newestBake.frame.startsAt > firstBake.frame.endsAt && pet.phoneValues(shareWeek: false, on: now).lastBake == newestBake,
      "the next completed bake replaces the sole stored memory")
_ = pet.respondToTaste(pet.tasteInvitation!.id, accept: false, now: now)
start(.baking)
tick += pet.hobby!.duration + config.companion.clockSeconds
now.addTimeInterval(pet.hobby!.duration + config.companion.clockSeconds)
pet.updateHobby(now: now, tick: tick, visible: true)
check(pet.hobby == nil && pet.tasteInvitation == nil && pet.state.lastBake == newestBake,
      "jumping over sleep cannot finish a bake or overwrite a real memory")
for reason in ["meal", "wash", "sick", "hidden", "sleep", "distraction"] {
  start(.baking)
  var visible = true
  switch reason {
  case "meal":
    var meal = realMeals[0]
    let parts = Calendar.current.dateComponents([.hour,.minute], from: now)
    meal.startMinute = parts.hour! * 60 + parts.minute!
    meal.endMinute = (meal.startMinute + 1) % 1440
    pet.c.dailyLife.meals = [meal]
  case "wash": pet.previewWash([.shower])
  case "sick": pet.state.sick = true
  case "hidden": visible = false
  case "sleep": pet.activity = .idle
  default: pet.activity = .distraction
  }
  pet.updateHobby(now: now, tick: tick, visible: visible)
  check(pet.hobby == nil && pet.tasteInvitation == nil, reason + " cancels the current hobby before completion")
  pet.c.dailyLife.meals = []; pet.wash = nil; pet.state.sick = false; pet.activity = .neutral
}
var picks: [HobbyAction] = []
pet.nextHobbyAt = now.addingTimeInterval(1)
pet.wateringSince = now
advance(2)
pet.wateringSince = nil
pet.updateHobby(now: now, tick: tick, visible: true)
check(pet.hobby != nil, "a short regular watering break cannot restart the longer idle delay forever")
pet.cancelHobby()
pet.state.hobbyBag = []
for _ in 0..<config.hobbies.activities.count {
  pet.nextHobbyAt = now
  pet.updateHobby(now: now, tick: tick, visible: true)
  picks.append(pet.hobby!.action)
  pet.cancelHobby()
}
check(Set(picks) == Set(HobbyAction.allCases), "the neutral bag visits every hobby before repeating")
_ = NSApplication.shared
let area = CGRect(x: -300, y: 64, width: 950, height: 640)
for x in [area.minX, area.midX, area.maxX-76] {
  for y in [area.minY, area.maxY-76] {
    let pet = CGRect(x: x, y: y, width: 76, height: 76)
    let box = TasteOfferPanel.placement(size: CGSize(width: 260, height: 100), pet: pet, area: area, gap: 14)
    precondition(area.contains(box) && !box.intersects(pet))
  }
}
let sample = TasteInvitation(id: UUID(), title: "草莓蛋糕", symbol: "🍰", expiresAt: Date().addingTimeInterval(90))
var answers: [Bool] = []
let card = TasteOfferPanel.content(for: sample, width: 230) { answers.append($0) }
let window = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 230, height: 100), styleMask: [.borderless,.nonactivatingPanel], backing: .buffered, defer: false)
window.contentView = card
let size = card.fittingSize
precondition(size.width > 100 && size.width <= 240 && size.height > 40 && size.height < 150)
window.setContentSize(size)
card.layoutSubtreeIfNeeded()
func buttons(_ view: NSView) -> [NSButton] {
  if let button = view as? NSButton { return [button] }
  return view.subviews.flatMap(buttons)
}
let choices = buttons(card)
precondition(choices.map(\.title) == ["好，嚐一口", "先不用"])
for choice in choices { choice.performClick(nil) }
check(answers == [true, false], "the offscreen taste card fits and both native buttons deliver their intended response")


print("\(passes) hobby checks passed")
