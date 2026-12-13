import AppKit
import EventKit
import Foundation
import SwiftUI

let source = URL(fileURLWithPath: CommandLine.arguments[1])
let c = try JSONDecoder().decode(Config.self, from: Data(contentsOf: source))
let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: dir) }
var passed = 0
func check(_ test: Bool, _ label: String) {
  guard test else { fatalError("FAILED: " + label) }
  passed += 1
  print("PASS " + label)
}
func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.00001 }
func date(_ offset: Int, _ hour: Int) -> Date {
  Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 1 + offset, hour: hour))!
}
func advance(_ s: inout PetState, _ time: Date, _ activity: Activity?, _ config: Config) {
  StatEngine.advance(&s, until: time, activity: activity, config: config)
}
check(
  ActivityClassifier.classify(app: "Xcode", title: "YouTube", idle: c.idleSeconds, config: c)
    == .idle, "idle priority")
check(
  ActivityClassifier.classify(app: "Xcode", title: "YouTube", idle: 0, config: c) == .distraction,
  "distraction priority")
check(
  ActivityClassifier.classify(app: "Safari", title: "pdf reading", idle: 0, config: c) == .study,
  "case-insensitive title")
check(
  ActivityClassifier.classify(app: "Finder", title: "", idle: 0, config: c) == .neutral,
  "neutral default")
check(
  PlanImporter.lines(" 1. [S] A\n• B\n\n 3、[L] C", config: c) == ["[S] A", "B", "[L] C"],
  "multiline import")
var s = PetState(c, now: date(0, 10))
advance(&s, date(0, 11), .study, c)
check(near(s.xp, 18) && near(s.food, 66) && near(s.studyMinutes, 60), "hour of study")
s.food = 10
advance(&s, date(0, 12), .study, c)
check(near(s.xp, 18), "hunger blocks workout XP")
s = PetState(c, now: date(0, 1))
advance(&s, date(0, 2), .study, c)
check(near(s.food, 70) && near(s.xp, 18) && near(s.studyMinutes, 60), "nighttime study")
s = PetState(c, now: date(0, 10))
s.xp = 170
advance(&s, date(1, 9), nil, c)
check(s.misses == 0 && !s.partialFirst, "first partial day")
advance(&s, date(3, 9), nil, c)
check(s.sick && near(s.xp, 140) && s.stage(c) == 1, "illness and stage loss")
s.studyMinutes = c.goal
advance(&s, date(4, 9), nil, c)
s.counts[Calendar.current.startOfDay(for: s.day)] = DayCount(due: 5, done: 3)
advance(&s, date(5, 9), nil, c)
check(!s.sick && s.successes == 2, "recovery with study and task goals")
var rested = c
rested.restDays = [Calendar.current.component(.weekday, from: date(5, 9))]
s.sick = true
let oldXP = s.xp
let oldMood = s.mood
let streak = s.successes
advance(&s, date(6, 9), .distraction, rested)
check(
  s.sick && s.successes == streak && near(s.xp, oldXP) && near(s.mood, oldMood),
  "rest day preserves streak and mood")
s = PetState(c, now: date(0, 9))
advance(&s, date(8, 9), nil, c)
check(near(s.food, 6) && s.misses == 7 && s.sick, "offline decay capped, all days settled")
let buddy = try Buddy(c, directory: dir)
let service = RemindersService(buddy)
let list = EKCalendar(for: .reminder, eventStore: service.store)
let historical = EKReminder(eventStore: service.store)
historical.title = "[L] Past"
historical.isCompleted = true
historical.completionDate = Date()
service.apply([historical], list)
check(buddy.state.xp == 0, "first sync baseline")
let earned = EKReminder(eventStore: service.store)
earned.title = "[L] Review"
earned.isCompleted = true
earned.completionDate = Date()
service.apply([historical, earned], list)
check(near(buddy.state.xp, 25) && near(buddy.state.food, 100), "completion reward and satiety cap")
earned.isCompleted = false
service.apply([historical, earned], list)
earned.isCompleted = true
service.apply([historical, earned], list)
check(near(buddy.state.xp, 25), "undo and recheck deduplication")
let restored = try Buddy(c, directory: dir)
check(
  restored.state.fed == buddy.state.fed && near(restored.state.xp, 25), "persistent reward ledger")
restored.state.sick = true
restored.feed(c.defaultSize)
check(near(restored.state.xp, 31), "sick reward multiplier")
let asset = dir.appendingPathComponent("Assets/stage1")
try FileManager.default.createDirectory(at: asset, withIntermediateDirectories: true)
let bitmap = NSBitmapImageRep(
  bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4,
  hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
try bitmap.representation(using: .png, properties: [:])!.write(
  to: asset.appendingPathComponent("walk_01.png"))
let sprites = try SpriteLoader(c, directory: dir)
check(
  sprites.sprite(stage: 4, action: "walk", index: 1) != nil
    && sprites.sprite(stage: 4, action: "walk", index: 2) == nil, "per-frame fallback")
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let panel = PetPanel(buddy)
let hitScreen = NSScreen.main!.visibleFrame
let fixtureOrigin = NSPoint(x: NSEvent.mouseLocation.x > hitScreen.midX ? hitScreen.minX + c.margin : hitScreen.maxX - c.width - c.margin, y: hitScreen.midY)
panel.setFrameOrigin(fixtureOrigin)
let behindPet = NSPanel(contentRect: panel.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
behindPet.isOpaque = false
behindPet.backgroundColor = .windowBackgroundColor
behindPet.hasShadow = false
behindPet.level = .floating
behindPet.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
behindPet.orderFrontRegardless()
panel.orderFrontRegardless()
panel.tick?.fireDate = .distantFuture
RunLoop.main.run(until: Date().addingTimeInterval(0.1))
let petTarget = panel.childWindows!.first!
func hitWindow(at point: NSPoint) -> Int {
  NSWindow.windowNumber(at: panel.convertPoint(toScreen: point), belowWindowWithWindowNumber: 0)
}
let originalPetX = buddy.x
let firstPetPoint = NSPoint(x: buddy.x, y: c.petSize / 2)
let blankPoint = NSPoint(x: c.width / 2, y: c.height - c.margin)
// AppKit reports ordered windows before WindowServer commits them under heavy build load.
// Keep the input poll disabled throughout and wait only for the backing fixture to appear.
let compositorDeadline = Date().addingTimeInterval(4)
while hitWindow(at: blankPoint) != behindPet.windowNumber && Date() < compositorDeadline {
  RunLoop.main.run(until: Date().addingTimeInterval(0.03))
}
check(hitWindow(at: firstPetPoint) == petTarget.windowNumber && hitWindow(at: blankPoint) == behindPet.windowNumber,
      "WindowServer sends a first-frame click to the pet and passes empty space to the window behind (pet \(hitWindow(at: firstPetPoint))/\(petTarget.windowNumber), blank \(hitWindow(at: blankPoint))/\(behindPet.windowNumber), target visible \(petTarget.isVisible), target \(petTarget.frame), scene \(panel.frame))")
buddy.x = c.width - c.petSize / 2
RunLoop.main.run(until: Date().addingTimeInterval(0.1))
check(hitWindow(at: NSPoint(x: buddy.x, y: firstPetPoint.y)) == petTarget.windowNumber
      && hitWindow(at: firstPetPoint) == behindPet.windowNumber,
      "the native click target follows the moving pet before the next pointer poll")
buddy.x = originalPetX
panel.tick?.fireDate = Date()
RunLoop.main.run(until: Date().addingTimeInterval(0.12))
check(
  panel.isVisible && !panel.isOpaque && panel.level == .floating
    && panel.collectionBehavior.contains(.canJoinAllSpaces),
  "transparent floating panel on all Spaces")
let screenPoint = panel.convertPoint(fromScreen: NSEvent.mouseLocation)
let overDish =
  buddy.visibleMeal(Date()).flatMap {
    c.dailyLife.dish(at: screenPoint, in: buddy.tableRect, meal: $0)
  } != nil
check(panel.ignoresMouseEvents == !overDish, "the decoration window passes through noninteractive areas")
let popover = PetPopover()
popover.animates = false
popover.contentViewController = NSHostingController(rootView: TaskPanelView(service: service))
panel.onClick = {
  popover.revealForEditing(above: NSPoint(x: buddy.x, y: c.petSize), in: panel.contentView!, margin: c.margin)
}
func petEvent(_ type: NSEvent.EventType, _ point: NSPoint, clicks: Int = 1) {
  let local = petTarget.convertPoint(fromScreen: panel.convertPoint(toScreen: point))
  let event = NSEvent.mouseEvent(
    with: type, location: local, modifierFlags: [], timestamp: 0, windowNumber: petTarget.windowNumber,
    context: nil, eventNumber: 1, clickCount: clicks, pressure: 1)!
  petTarget.sendEvent(event)
}
check(petTarget.contentView?.acceptsFirstMouse(for: nil) == true, "pet accepts the first click from another app")
let headPoint = NSPoint(x: buddy.x, y: c.petSize * (1 + c.companion.headMin) / 2)
petEvent(.leftMouseDown, headPoint)
petEvent(.leftMouseUp, headPoint)
RunLoop.main.run(until: Date().addingTimeInterval(0.15))
check(
  popover.isShown
    && (popover.contentViewController?.view.frame.width ?? 0) >= c.appearance.taskWidth,
  "one head click shows the task panel")
let firstTaskWindow = popover.contentViewController?.view.window
let bodyPoint = NSPoint(x: buddy.x, y: c.petSize * c.companion.headMin / 2)
petEvent(.leftMouseDown, bodyPoint, clicks: 2)
petEvent(.leftMouseUp, bodyPoint, clicks: 2)
check(popover.isShown && popover.contentViewController?.view.window === firstTaskWindow,
      "a repeated body click keeps the same task panel open")
popover.close()
let oldOrigin = panel.frame.origin
let dragPoint = NSPoint(x: bodyPoint.x + c.dragThreshold + 1, y: bodyPoint.y)
petEvent(.leftMouseDown, bodyPoint)
petEvent(.leftMouseDragged, dragPoint)
let frameKey = "NSWindow Frame StudyBuddyPet"
let savedOrigin = UserDefaults.standard.object(forKey: frameKey)
petEvent(.leftMouseUp, bodyPoint)
UserDefaults.standard.set(savedOrigin, forKey: frameKey)
check(panel.dragged && panel.frame.origin != oldOrigin && !popover.isShown, "dragging the pet moves it without opening tasks")
panel.setFrameOrigin(oldOrigin)
let settings = NSHostingController(rootView: SettingsView(service: service))
check(settings.view.fittingSize.width >= c.appearance.settingsWidth, "settings layout")
panel.orderOut(nil)
check(!panel.isVisible && !petTarget.isVisible, "hiding the pet also releases its native hit region")
behindPet.orderOut(nil)
check(panel.tick == nil, "hidden pet stops pointer and movement polling")
panel.orderFrontRegardless()
let resumedTicker = panel.tick
panel.orderFrontRegardless()
check(panel.tick?.isValid == true && panel.tick === resumedTicker, "showing the pet restarts just one movement timer")
panel.orderOut(nil)
var session = FocusSet()
let rules = c.companion
_ = session.update(studying: true, now: 0, settings: rules)
check(
  session.rep(1199, rules) == nil && !session.update(studying: false, now: 1199, settings: rules)
    && session.start == nil, "19:59 interruption discards streak")
_ = session.update(studying: true, now: 2000, settings: rules)
_ = session.update(studying: true, now: 2300, settings: rules)
check(
  session.start == 2000 && session.rep(3200, rules) == 1, "study sources share uninterrupted timer")
check(
  session.rep(3212, rules) == 9 && !session.update(studying: false, now: 3212, settings: rules),
  "ninth rep interruption earns no set")
_ = session.update(studying: true, now: 4000, settings: rules)
check(
  !session.update(studying: true, now: 5214.9, settings: rules)
    && session.update(studying: true, now: 5215, settings: rules)
    && !session.update(studying: true, now: 5215, settings: rules),
  "ten full reps award exactly once")
let dog = GrowingSprite(
  resourceDirectory: source.deletingLastPathComponent().appendingPathComponent("Chihuahua"))
buddy.state.xp = (c.stages[1] + c.stages[2]) / 2
check(near(buddy.state.physique(c), 2.5), "XP maps to intermediate physique")
let anchors = [2.0, 2.5, 3.0].compactMap {
  dog.image(action: "idle", physique: $0)?.tiffRepresentation
}
check(anchors.count == 3 && Set(anchors).count == 3, "intermediate physique has distinct artwork")
let arms = [0.0, 1.0].compactMap {
  dog.image(action: "workout", physique: 2.5, lowered: $0)?.tiffRepresentation
}
check(arms.count == 2 && arms[0] != arms[1], "dumbbell changes position within a rep")
let before = buddy.state.gardenVisits ?? 0
buddy.state.sick = false
buddy.x = buddy.gardenTarget
buddy.nextVisit = .distantPast
buddy.garden(now: Date())
buddy.garden(now: Date().addingTimeInterval(rules.wateringSeconds + 1))
let grown = try Buddy(c, directory: dir)
check(grown.state.gardenVisits == before + 1, "watering grows plant and persists")
buddy.heartUntil = .distantPast
var headOpens = 0
panel.onClick = { headOpens += 1 }
for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
  let e = NSEvent.mouseEvent(
    with: type, location: NSPoint(x: buddy.x, y: c.petSize * 0.6), modifierFlags: [], timestamp: 0,
    windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
  panel.sendEvent(e)
}
check(buddy.heartUntil > Date() && headOpens == 1, "head pat gives a heart and opens tasks once")
func season(_ month: Int, _ day: Int) -> String? {
  rules.holiday(
    on: Calendar.current.date(from: DateComponents(year: 2026, month: month, day: day))!)?.symbol
}
check(
  season(12, 8) == "🎄" && season(10, 31) == "🎃" && season(2, 1) == nil,
  "seasonal decoration windows")
func at(_ year: Int, _ month: Int, _ day: Int, _ h: Int = 0, _ m: Int = 0) -> Date {
  Calendar.current.date(
    from: DateComponents(year: year, month: month, day: day, hour: h, minute: m))!
}
let eve = rules.holiday(on: at(2026, 12, 31, 23, 59))
let jan = rules.holiday(on: at(2027, 1, 1))
check(
  eve?.symbol == "🎄" && eve?.effect == "snow" && jan?.symbol == "🎉" && jan?.effect == nil,
  "New Year changes decoration and stops snow at midnight")
check(
  rules.holiday(on: at(2027, 1, 4)) == nil && rules.holiday(on: at(2027, 10, 31))?.effect == nil,
  "snow stays off outside Christmas")
let life = c.dailyLife
let dinner = life.meal(at: at(2026, 12, 8, 18))!
for (id, start, end) in [("breakfast", 420, 600), ("lunch", 690, 840), ("dinner", 1050, 1230)] {
  func slot(_ minute: Int) -> String? {
    life.meal(at: at(2026, 12, 8, minute / 60, minute % 60))?.id
  }
  check(
    slot(start - 1) == nil && slot(start) == id && slot(end - 1) == id && slot(end) == nil,
    id + " window boundaries")
}
let table = buddy.tableRect
for index in dinner.dishes.indices {
  let pt = CGPoint(
    x: table.minX + (Double(index) + 0.5) * table.width / Double(dinner.dishes.count),
    y: table.height * 0.67)
  check(life.dish(at: pt, in: table, meal: dinner) == index, "select buffet dish " + String(index))
}
buddy.state.food = 30
let mealXP = buddy.state.xp
buddy.serve(0, now: at(2026, 12, 8, 18))
buddy.serve(1, now: at(2026, 12, 8, 18))
check(
  buddy.mealDish == 1 && near(buddy.state.food, 30 + life.mealSatiety)
    && buddy.state.xp == mealXP, "different dinner reactions, one daily satiety reward")
buddy.serve(2, now: at(2026, 12, 8, 21))
check(buddy.mealDish == 1, "buffet rejects orders after closing")
let mealDir = dir.appendingPathComponent("meals")
try FileManager.default.createDirectory(at: mealDir, withIntermediateDirectories: true)
let diner = try Buddy(c, directory: mealDir)
diner.state.food = 15
for (i, hour) in [7, 12, 18].enumerated() {
  let mealTime = at(2026, 12, 8, hour)
  diner.x = 0
  diner.updateMeal(now: mealTime)
  check(diner.approachingMeal, "approaches buffet without click " + String(hour))
  for _ in 0..<100 { diner.advance(0.1) }
  diner.updateMeal(now: mealTime.addingTimeInterval(10))
  check(
    !diner.approachingMeal && diner.mealDish == 0 && diner.ateAt == mealTime.addingTimeInterval(10),
    "eats autonomously " + String(hour))
  diner.updateMeal(now: mealTime.addingTimeInterval(11 + life.biteInterval))
  check(
    diner.mealDish == 1 && near(diner.state.food, 15 + Double(i + 1) * life.mealSatiety),
    "cycles dishes and credits once " + String(hour))
}
let reopened = try Buddy(c, directory: mealDir)
reopened.x = reopened.seatX
reopened.updateMeal(now: at(2026, 12, 8, 19))
check(near(reopened.state.food, diner.state.food), "relaunch during meal preserves single reward")
let preUpgrade = try Buddy(c, directory: mealDir)
preUpgrade.state.lastDinner = at(2026, 12, 8, 18)
preUpgrade.state.lastMeals = nil
let originalFood = preUpgrade.state.food
preUpgrade.serve(0, now: at(2026, 12, 8, 19))
check(near(preUpgrade.state.food, originalFood), "legacy dinner reward stays credited")
let savedSets = buddy.state.completedSets
for i in life.exercises.indices {
  buddy.preview(i)
  check(buddy.exerciseIndex == i && buddy.action == "workout", "preview " + life.exercises[i].name)
}
buddy.previewStart -= Double(life.previewReps) * rules.repSeconds + 1
buddy.notices()
check(
  buddy.previewIndex == nil && buddy.state.completedSets == savedSets,
  "previews expire without awarding sets")
buddy.activity = .study
for i in life.exercises.indices {
  buddy.state.completedSets = i
  buddy.focus = FocusSet()
  _ = buddy.focus.update(
    studying: true, now: buddy.uptime - rules.focusSeconds - 1, settings: rules)
  check(buddy.exerciseIndex == i && buddy.activeSet, "focus rotation: " + life.exercises[i].name)
}
let washDir = dir.appendingPathComponent("hygiene")
try FileManager.default.createDirectory(at: washDir, withIntermediateDirectories: true)
let pup = try Buddy(c, directory: washDir)
let washSettings = life.hygiene
let morning = at(2026, 12, 8, 7)
let shower = at(2026, 12, 8, 21, 30)
let bedtime = at(2026, 12, 8, 22, 15)
var tick = 0.0
func washTick(_ date: Date, _ visible: Bool = true) {
  tick += rules.clockSeconds
  pup.updateWash(now: date, tick: tick, visible: visible)
}
func playWash(_ action: WashAction, at date: Date) {
  for _ in 0...Int(ceil(washSettings.step(action).seconds / rules.clockSeconds)) {
    washTick(date)
  }
}
check(washSettings.valid && washSettings.schedule.count == 3, "default bathroom schedule")
washTick(morning.addingTimeInterval(-1))
check(pup.wash == nil, "no early morning wash")
washTick(morning)
check(pup.wash?.action == .brush && pup.visibleMeal(morning) == nil, "morning brush before breakfast")
let still = pup.wash?.elapsed
washTick(morning, false)
washTick(morning, false)
washTick(morning)
check(pup.wash?.elapsed == still, "hidden time does not consume wash")
playWash(.brush, at: morning)
check(pup.wash?.action == .washFace, "wash face follows brushing")
playWash(.washFace, at: morning)
check(pup.wash == nil && pup.visibleMeal(morning)?.id == "breakfast", "return to morning buffet")
let savedPup = try Buddy(c, directory: washDir)
savedPup.updateWash(now: morning, tick: 0, visible: true)
check(savedPup.wash == nil, "finished morning is not replayed after relaunch")
washTick(shower)
check(pup.wash?.action == .shower, "nightly shower on local clock")
playWash(.shower, at: shower)
washTick(bedtime)
check(pup.wash?.action == .brush, "bedtime brushing")
playWash(.brush, at: bedtime)
check(pup.wash?.action == .washFace, "bedtime face wash")
playWash(.washFace, at: bedtime)
check(pup.state.lastWashDays?.count == 3 && pup.wash == nil, "three independent daily slots")
let nextMorning = morning.addingTimeInterval(86400)
washTick(nextMorning)
check(pup.wash?.action == .brush, "fresh routine on next local date")
let trainee = try Buddy(c, directory: washDir)
trainee.activity = .study
let fullSet = rules.focusSeconds + rules.repSeconds * Double(rules.reps)
_ = trainee.focus.update(studying: true, now: trainee.uptime - fullSet + rules.repSeconds / 2, settings: rules)
trainee.updateFocus(studying: false)
check(trainee.state.showerDueSince == nil, "cancelled set skips shower")
_ = trainee.focus.update(studying: true, now: trainee.uptime - fullSet - 1, settings: rules)
trainee.updateFocus(studying: true)
let due = trainee.state.showerDueSince!
trainee.updateWash(now: due, tick: 0, visible: true)
check(trainee.wash?.action == .shower, "finishing a real set triggers shower")
for n in 1...Int(ceil(washSettings.shower.seconds / rules.clockSeconds)) {
  trainee.updateWash(now: due, tick: Double(n) * rules.clockSeconds, visible: true)
}
check(trainee.state.showerDueSince == nil, "one shower consumes completed-set event")
let late = try Buddy(c, directory: washDir)
late.state.lastWashDays = nil
late.state.showerDueSince = nil
late.updateWash(now: at(2026, 12, 8, 12), tick: 0, visible: true)
check(late.wash == nil, "no stale morning at noon")
late.previewWash([.washFace])
check(late.wash?.action == .washFace && late.state.lastWashDays == nil, "preview does not claim scheduled routine")
let overlap = try Buddy(c, directory: washDir)
overlap.state.lastWashDays = nil
overlap.state.showerDueSince = shower
overlap.ateAt = shower
overlap.mealDish = 0
overlap.updateWash(now: shower, tick: 0, visible: true)
check(overlap.wash == nil, "finish chewing before entering the shower")
let afterBite = shower.addingTimeInterval(life.eatingSeconds)
overlap.updateWash(now: afterBite, tick: 1, visible: true)
if case .workout = overlap.wash?.source { check(true, "post-exercise shower first") }
else { fatalError("Expected post-exercise shower") }
for n in 1...Int(ceil(washSettings.shower.seconds / rules.clockSeconds)) {
  overlap.updateWash(now: afterBite, tick: 1 + Double(n) * rules.clockSeconds, visible: true)
}
if case .schedule(let id, _) = overlap.wash?.source {
  check(id == "eveningShower", "night shower remains due after workout shower")
} else { fatalError("Expected a separate scheduled shower") }
overlap.updateWash(now: shower, tick: 30, visible: false)
overlap.updateWash(now: nextMorning, tick: 300, visible: true)
check(overlap.wash?.action == .brush, "showing pet next morning drops a stale interrupted night routine")
let weekRules = c.weeklyLife
check(weekRules.valid, "weekly appearance configuration")
let styles = (7...11).compactMap { weekRules.outfit(on: at(2026,12,$0,15))?.style.rawValue }
let nextStyles = (14...18).compactMap { weekRules.outfit(on: at(2026,12,$0,15))?.style.rawValue }
check(styles.count == 5 && nextStyles.count == 5 && Set(styles + nextStyles).count == 10,
      "ten distinct garments alternate between two workweeks")
check(styles == (21...25).compactMap { weekRules.outfit(on: at(2026,12,$0,15))?.style.rawValue },
      "weekday rotation repeats after two weeks")
let saturday = at(2026,12,12,15)
let sunday = at(2026,12,13,15)
check(weekRules.outfit(on:saturday) == nil && weekRules.weekend(at:saturday) == weekRules.weekend(at:sunday),
      "Saturday and Sunday share the holiday")
check(weekRules.weekend(at:at(2026,12,12,9,59)) == nil && weekRules.weekend(at:at(2026,12,12,17)) == nil,
      "daytime window has exact boundaries")
check(weekRules.weekend(at:at(2022,12,31,15)) == weekRules.weekend(at:at(2023,1,1,15)), "weekend across year boundary")
let beachDir = dir.appendingPathComponent("weekend")
try FileManager.default.createDirectory(at:beachDir,withIntermediateDirectories:true)
let beach = try Buddy(c,directory:beachDir)
beach.updateLounge(now:saturday,visible:false)
check(beach.nextLounge == nil, "hidden pet does not reserve a holiday")
beach.updateLounge(now:at(2026,12,12,12),visible:true)
check(beach.nextLounge == nil, "weekend meals keep priority")
beach.updateLounge(now:saturday,visible:true)
let planned = beach.nextLounge!.start
check((weekRules.delayMin...weekRules.delayMax).contains(planned.timeIntervalSince(saturday)), "bounded random start")
beach.updateLounge(now:planned,visible:true)
check(beach.loungeUntil != nil && beach.action == "lounge", "sun chair starts and pet stops roaming")
beach.wash = WashSession(source:.preview,actions:[.shower])
beach.updateLounge(now:planned.addingTimeInterval(1),visible:true)
check(beach.loungeUntil == nil, "wash preempts chair")
let weekendReload = try Buddy(c,directory:beachDir)
weekendReload.updateLounge(now:sunday,visible:true)
check(weekendReload.nextLounge == nil && weekendReload.loungeUntil == nil, "same holiday not replayed on Sunday after restart")
weekendReload.updateLounge(now:at(2026,12,19,15),visible:true)
check(weekendReload.nextLounge != nil, "following weekend eligible again")
let demoDog = try Buddy(c,directory:dir)
demoDog.previewLounge(now:saturday)
check(demoDog.loungeUntil != nil && demoDog.state.lastLoungeWeekend == nil,"preview does not spend a holiday")
demoDog.updateLounge(now:saturday.addingTimeInterval(weekRules.previewSeconds),visible:true)
check(demoDog.loungeUntil == nil, "preview returns to normal life")
demoDog.previewOutfit(weekRules.outfits[0])
check(demoDog.outfit(on:Date())?.style == .knit, "menu selects a specific outfit")
let returnDate = Date().addingTimeInterval(weekRules.previewSeconds + 1)
demoDog.updateLounge(now:returnDate,visible:true)
check(demoDog.tryOn == nil && demoDog.outfit(on:returnDate)?.style == weekRules.outfit(on:returnDate)?.style,
      "outfit switches back to the calendar")
let firstMonday = at(2026,12,7,0)
let lateMonday = at(2026,12,7,23,59)
check(weekRules.pin(on:firstMonday).symbol == weekRules.pin(on:lateMonday).symbol,
      "the pin stays with the dog all day")
let mondayPins = (0..<4).map { offset in
  weekRules.pin(on:Calendar.current.date(byAdding:.weekOfYear,value:offset,to:firstMonday)!).symbol
}
check(Set(mondayPins).count == 4, "same weekday outfit shows four different pins")
check(beach.loungeJuice != nil && weekendReload.state.lastJuiceName == beach.loungeJuice?.name,
      "actual weekend drink survives relaunch")
weekendReload.updateLounge(now:weekendReload.nextLounge!.start,visible:true)
check(weekendReload.loungeJuice != nil && weekendReload.loungeJuice != beach.loungeJuice,
      "consecutive weekends get different drinks")
let actualJuice = weekendReload.state.lastJuiceName
weekendReload.previewLounge()
let sampleJuice = weekendReload.loungeJuice
weekendReload.previewLounge()
check(sampleJuice != weekendReload.loungeJuice && weekendReload.state.lastJuiceName == actualJuice,
      "preview changes drink without altering weekend history")
var onlyJuice = weekRules
onlyJuice.juices = [weekRules.juices[0]]
check(onlyJuice.chooseJuice(after:onlyJuice.juices[0].name) == onlyJuice.juices[0],
      "one configured drink remains usable")
let closetDir = dir.appendingPathComponent("closet")
try FileManager.default.createDirectory(at: closetDir, withIntermediateDirectories: true)
let model = try Buddy(c, directory: closetDir)
for entry in weekRules.closet {
  model.changeClothes(to: entry.id, forGym: false)
  check(model.outfit(on: saturday)?.style == entry.look.style, "wear " + entry.look.name + " on any day")
}
for kit in weekRules.gymKits {
  model.changeClothes(to: kit.cut.rawValue, forGym: true)
  check(model.gymKit(for: 0)?.cut == kit.cut && model.gymKit(for: 21)?.cut == kit.cut, "fixed " + kit.name)
}
let remembered = try Buddy(c, directory: closetDir)
check(remembered.outfit(on: saturday)?.style == model.outfit(on: saturday)?.style &&
      remembered.gymKit(for: 0)?.cut == model.gymKit(for: 0)?.cut, "both wardrobe selections survive relaunch")
remembered.changeClothes(to: "fur", forGym: true)
check(remembered.gymKit(for: 1) == nil && remembered.outfit(on: saturday) != nil, "bare workout retains street clothes")
remembered.changeClothes(to: nil, forGym: true)
check(weekRules.gymKits.indices.allSatisfy { remembered.gymKit(for: $0)?.cut == weekRules.gymKits[$0].cut } &&
      remembered.gymKit(for: weekRules.gymKits.count) == nil, "auto workout rotation includes original fur")
remembered.changeClothes(to: "fur", forGym: false)
check(remembered.outfit(on: firstMonday) == nil, "bare daytime")
remembered.changeClothes(to: nil, forGym: false)
check(remembered.outfit(on: firstMonday)?.style == weekRules.outfit(on: firstMonday)?.style, "return to calendar wardrobe")
let storyDir = dir.appendingPathComponent("journal")
try FileManager.default.createDirectory(at:storyDir,withIntermediateDirectories:true)
let gardener = try Buddy(c,directory:storyDir)
gardener.state.gardenVisits = c.companion.plants.count - 1
gardener.finishWatering(at:morning)
check(gardener.state.basket == 1 && gardener.state.gardenVisits == 0, "ripe crop enters basket and planting restarts")
check(gardener.visibleMeal(morning)?.dishes.last?.name == c.journal.crop.name, "fresh crop reaches breakfast table")
gardener.x = gardener.seatX
gardener.updateMeal(now:morning)
check(gardener.state.basket == 0 && gardener.servedSymbol == c.journal.crop.symbol, "first bite eats one garden serving")
check(gardener.state.notes?.count == 2 && gardener.state.notes?.last?.text.contains(c.journal.crop.name) == true, "harvest and breakfast recorded once")
let diaryReload = try Buddy(c,directory:storyDir)
check(diaryReload.state.notes?.count == 2 && diaryReload.state.basket == 0, "journal and crop consumption persisted together")
gardener.state.gardenVisits = c.companion.plants.count-1
gardener.state.basket = c.journal.basketCapacity
gardener.finishWatering(at:morning)
check(gardener.state.gardenVisits == c.companion.plants.count-1 && gardener.state.basket == c.journal.basketCapacity, "full basket keeps ripe plant")
for _ in 0...c.journal.limit { gardener.record("🐾","test",at:morning) }
check(gardener.state.notes?.count == c.journal.limit, "journal history is bounded")
let snap = CompanionSnapshot(format:CompanionSnapshot.identifier,updatedAt:morning,values:gardener.snapshotValues)
let snapData = try JSONEncoder().encode(snap)
let checkSnap = try JSONDecoder().decode(CompanionSnapshot.self,from:snapData).checked()
check(checkSnap == snap && !String(decoding:snapData,as:UTF8.self).contains("test"), "phone snapshot shares only aggregate pet values")
check(checkSnap.values.vitalityPercent == 100 && checkSnap.values.sick == false, "healthy posture is shared with the phone")
var thinSnap = snap
thinSnap.values.thinness = 0.36
check((try? thinSnap.checked())?.values.vitalityPercent == 64, "desktop and phone convert the same body condition percentage")
thinSnap.values.thinness = 1.1
check((try? thinSnap.checked()) == nil, "phone rejects out-of-range body condition")
var badSnap = snap
badSnap.values.stage = -1
check((try? badSnap.checked()) == nil, "phone rejects invalid stage")
let invitation = RoomInvite()
check(RoomInvite(url:invitation.url) == invitation, "share link round trip")
check(RoomInvite(url:URL(string:"studybuddy://room/" + invitation.id.uuidString)!) == nil, "missing room ticket rejected")
check(RoomInvite(url:URL(string:"https://example.com/" + invitation.id.uuidString)!) == nil, "foreign invite scheme rejected")
let museID = UUID()
func museJSON(_ rev:Int,_ due:String = "2026-12-10") -> Data {
  Data(("{\"format\":\"StudyBuddy.Muse.v1\",\"tasks\":[{\"id\":\"" + museID.uuidString +
    "\",\"revision\":" + String(rev) + ",\"title\":\"Testing\",\"due\":\"" + due + "\",\"completed\":false}]}").utf8)
}
let planV1 = try MusePlan.read(museJSON(1))
let planV2 = try MusePlan.read(museJSON(2))
let imported = EKReminder(eventStore:EKEventStore())
imported.url = MusePlan.marker(planV1.tasks[0])
let additions = try planV1.changes(in:[])
let repeats = try planV1.changes(in:[imported])
let changes = try planV2.changes(in:[imported])
check(additions.count == 1 && repeats.isEmpty && changes.first?.existing === imported, "Muse stable UUID and revision update original once")
imported.url = MusePlan.marker(planV2.tasks[0])
let older = try planV1.changes(in:[imported])
check(older.isEmpty, "old Muse export cannot roll back a newer reminder")
check((try? MusePlan.read(museJSON(1,"2026-02-30"))) == nil && MusePlan.components(nil) == nil, "Muse date validation preserves undated tasks")
let emptyPlan = try MusePlan.read(Data(#"{"format":"StudyBuddy.Muse.v1","tasks":[]}"#.utf8))
let noDelete = try emptyPlan.changes(in:[imported])
check(noDelete.isEmpty, "empty linked Muse export never clears the list")
var mirror = PetState(c, now: Date())
let item1 = planV1.tasks[0]
let completed = MusePlan.Item(id: item1.id, revision: 3, title: item1.title, due: nil, completed: true)
let donePlan = MusePlan(format: planV1.format, tasks: [completed])
check(planV1.observe(state: &mirror, source: "room").visible == [item1], "Muse file mode shows source items without Reminders")
check(donePlan.observe(state: &mirror, source: "room").rewards == [completed], "Muse completion feeds once without Reminders")
check(donePlan.observe(state: &mirror, source: "room").rewards.isEmpty, "repeated file completion does not feed twice")
check(planV1.observe(state: &mirror, source: "room").visible.first?.completed == true, "older file cannot reopen already completed item")
var baselineState = PetState(c, now: Date())
check(donePlan.observe(state: &baselineState, source: "room").rewards.isEmpty, "initial completed Muse history never grants new rewards")
check(mirror.fed.contains(MusePlan.rewardKey(item1.id)), "reward key is stable across EventKit and file mode")

let recapSunday = at(2027, 1, 3, 23, 58)
let recapMonday = at(2027, 1, 4)
let recapCal = RecapCalendar.local
let recapWeek = RecapCalendar.week(of: recapSunday, offset: 0, calendar: recapCal)
check(recapWeek.first == at(2026, 12, 28) && recapWeek.last == at(2027, 1, 3), "recap week spans New Year Monday to Sunday")
let dstWeek = RecapCalendar.week(of: at(2027, 3, 14), offset: 0, calendar: recapCal)
check(dstWeek.count == 7 && dstWeek.allSatisfy { recapCal.component(.hour, from: $0) == 0 }, "weekly dates stay at local midnight around DST")
var recapHistory = PetState(c, now: recapSunday)
advance(&recapHistory, recapMonday.addingTimeInterval(90), .study, c)
check(recapHistory.recapDays?[20270103]?.focusSeconds == 120 && recapHistory.recapDays?[20270104]?.focusSeconds == 90, "focus split at calendar midnight with fractional minutes")
advance(&recapHistory, recapMonday.addingTimeInterval(600), nil, c)
advance(&recapHistory, recapMonday.addingTimeInterval(900), .distraction, c)
check(recapHistory.recapDays?[20270104]?.focusSeconds == 90, "offline and distracted time excluded from recap")
recapHistory.tally(.workout("飛鳥"), on: recapMonday, config: c)
recapHistory.tally(.task, on: recapMonday, config: c)
recapHistory.tally(.dish("飯糰"), on: recapMonday, config: c)
let recapData = try JSONEncoder().encode(recapHistory)
let recapRestored = try JSONDecoder().decode(PetState.self, from: recapData)
check(recapRestored.recapDays == recapHistory.recapDays && recapRestored.recapDays?[20270104]?.tasks == 1, "recap survives JSON round trip")
check(RecapDay.leaders(["a": 2,"b": 2,"c": 1]) == "a、b", "tied favorites are both shown")
var legacyObject = try JSONSerialization.jsonObject(with: recapData) as! [String: Any]
legacyObject.removeValue(forKey: "recapDays")
let recapLegacy = try JSONDecoder().decode(PetState.self, from: JSONSerialization.data(withJSONObject: legacyObject))
check(recapLegacy.recapDays == nil && recapLegacy.studyMinutes == recapHistory.studyMinutes, "legacy days decode without invented totals")
recapHistory.tally(.task, on: at(2027, 1, 18), config: c)
check(recapHistory.recapDays?[20270104] == nil && recapHistory.recapDays?[20270118]?.tasks == 1, "recap drops expired weeks")
let pickDir = dir.appendingPathComponent("hand-pick")
let recapPick = try Buddy(c, directory: pickDir)
recapPick.state.last = recapMonday
recapPick.state.gardenVisits = 0
check(!recapPick.harvest(at: recapMonday, byHand: true), "immature plant cannot be picked")
recapPick.state.gardenVisits = c.companion.plants.count - 1
recapPick.state.basket = c.journal.basketCapacity
check(!recapPick.harvest(at: recapMonday, byHand: true) && recapPick.cropIsRipe, "full harvest basket leaves fruit on plant")
recapPick.state.basket = 0
check(recapPick.harvest(at: recapMonday, byHand: true) && !recapPick.harvest(at: recapMonday, byHand: true), "repeated harvest click gives one fruit")
let pickedAgain = try Buddy(c, directory: pickDir)
check(pickedAgain.state.basket == 1 && pickedAgain.state.recapDays?[20270104]?.harvests == 1 && pickedAgain.state.notes?.count == 1, "harvest, journal and weekly total saved together")
let companionTimer = TaskCompanion()
var outcomes: [(PlannedSession, TaskCompanion.Finish)] = []
companionTimer.onFinish = { outcomes.append(($0, $1)) }
companionTimer.begin(id: "fixture", title: "辦文件", minutes: 1, now: 0, activity: .neutral)
companionTimer.begin(id: "other", title: "另一件事", minutes: 2, now: 1, activity: .study)
check(companionTimer.session?.taskID == "fixture", "a second choice cannot replace active accompaniment")
companionTimer.update(now: 12, activity: .distraction)
check(companionTimer.earned(at: 70) == 12 && companionTimer.start == nil, "YouTube time excluded from planned work")
companionTimer.update(now: 75, activity: .idle)
companionTimer.update(now: 80, activity: .study)
companionTimer.setPaused(true, now: 88, activity: .study)
check(companionTimer.earned(at: 100) == 20, "explicit pause checkpoints neutral and study time")
let timerCheckpoint = try JSONDecoder().decode(PlannedSession.self, from: JSONEncoder().encode(companionTimer.snapshot(at: 100)!))
let restoredTimer = TaskCompanion(saved: timerCheckpoint)
restoredTimer.update(now: 900, activity: .study)
check(restoredTimer.paused && restoredTimer.earned(at: 1000) == 20, "relaunch never counts offline time")
companionTimer.setPaused(false, now: 101, activity: .neutral)
companionTimer.update(now: 109, activity: nil)
companionTimer.update(now: 500, activity: .neutral)
companionTimer.reconcile(id: "fixture", title: "修正後名稱", completed: false, now: 501)
check(companionTimer.session?.title == "修正後名稱" && companionTimer.earned(at: 504) == 32, "renames preserve progress and sleep adds no minutes")
companionTimer.update(now: 540, activity: .neutral)
companionTimer.update(now: 560, activity: .neutral)
check(outcomes.count == 1 && outcomes[0].0.earned == 60 && outcomes[0].1 == .target, "reaching target ends once and caps elapsed")
companionTimer.begin(id: "fixture", title: "新的陪伴", minutes: 1, now: 570, activity: .study)
companionTimer.reconcile(id: "other", title: "不同待辦", completed: true, now: 579)
companionTimer.reconcile(id: "fixture", title: "新的陪伴", completed: true, now: 581)
check(outcomes.count == 2 && outcomes[1].0.earned == 11 && outcomes[1].1 == .source, "only completing selected source ends its timer")
let phoneRecap = recapPick.phoneValues(shareWeek: true, on: recapMonday)
check(phoneRecap.week?.startsOn == "2027-01-04" && phoneRecap.week?.harvests == 1, "opted-in phone recap uses matching Monday and harvest count")
check(recapPick.phoneValues(shareWeek: false, on: recapMonday).week == nil, "default snapshot omits weekly activity data")
let outOfWeek = recapPick.phoneValues(shareWeek: true, on: at(2027, 1, 18))
check(outOfWeek.week == nil, "previous-week totals cannot be labeled as a new week")
let phoneFixture = CompanionSnapshot(format: CompanionSnapshot.identifier, updatedAt: recapMonday, values: phoneRecap)
let encodedPhone = try JSONEncoder().encode(phoneFixture)
let readPhone = try JSONDecoder().decode(CompanionSnapshot.self, from: encodedPhone).checked()
check(readPhone == phoneFixture, "shared phone snapshot validates with weekly totals")
var badWeek = phoneFixture
badWeek.values.week?.startsOn = "2027-02-31"
check((try? badWeek.checked()) == nil, "invalid weekly snapshot date rejected")
let oldPhone = Data(#"{"format":"StudyBuddy.snapshot.v1","updatedAt":820000000,"values":{"stage":1,"sets":2,"harvest":0,"food":50,"mood":80}}"#.utf8)
let oldPhoneSnapshot = try JSONDecoder().decode(CompanionSnapshot.self, from: oldPhone).checked()
check(oldPhoneSnapshot.values.vitalityPercent == nil, "older snapshots display without inventing a health reading")
check(oldPhoneSnapshot.values.week == nil, "existing iCloud files still load without a weekly section")
let inboxSample = dir.appendingPathComponent("Muse-link.json")
let inboxBytes = museJSON(1)
try inboxBytes.write(to: inboxSample, options: .atomic)
let firstExport = try MuseExport(url: inboxSample, matching: nil)
check(firstExport.plan?.tasks.count == 1 && firstExport.modified != nil, "first valid export has a dated source receipt")
let laterExport = at(2027, 1, 5, 10)
try FileManager.default.setAttributes([.modificationDate: laterExport], ofItemAtPath: inboxSample.path)
let repeatedExport = try MuseExport(url: inboxSample, matching: firstExport.data)
check(repeatedExport.modified == laterExport && repeatedExport.plan == nil, "identical export advances receipt without reapplying tasks")
try Data("partial write".utf8).write(to: inboxSample, options: .atomic)
check((try? MuseExport(url: inboxSample, matching: firstExport.data)) == nil, "invalid export cannot receive a healthy receipt")
try inboxBytes.write(to: inboxSample, options: .atomic)
let repairedExport = try MuseExport(url: inboxSample, matching: firstExport.data)
check(repairedExport.plan == nil && repairedExport.modified != nil, "restoring unchanged valid bytes recovers the source receipt")
let testDay = at(2027, 1, 5, 12)
let dueToday = MusePlan.Item(id: UUID(), revision: 1, title: "today", due: "2027-01-05", completed: false)
let dueLater = MusePlan.Item(id: UUID(), revision: 1, title: "later", due: "2027-01-06", completed: false)
let closedUndated = MusePlan.Item(id: UUID(), revision: 1, title: "closed", due: nil, completed: true)
let sourceItems = [closedUndated, dueLater, dueToday]
check(TaskScope.completed.items(in: sourceItems, today: testDay) == [closedUndated], "completed Muse tasks remain findable without due dates")
check(TaskScope.today.items(in: sourceItems, today: testDay) == [dueToday] && TaskScope.open.items(in: sourceItems, today: testDay) == [dueToday, dueLater], "today and open filters keep independent scopes")
let agendaDate = at(2027, 1, 5, 8)
var agendaState = PetState(c, now: agendaDate)
let agendaBreakfast = c.dailyLife.meals.first { $0.id == "breakfast" }!
let agendaMorning = c.dailyLife.hygiene.schedule.first { $0.id == "morning" }!
let agendaToday = Calendar.current.startOfDay(for: agendaDate)
var agendaEntries = c.agenda(at: agendaDate, state: agendaState)
check(agendaEntries.filter { $0.kind == .meal }.count == c.dailyLife.meals.count && agendaEntries.map(\.start) == agendaEntries.map(\.start).sorted(), "daily agenda follows configured meals in time order")
check(agendaEntries.first { $0.title == agendaBreakfast.name }?.phase == .available, "agenda matches actual breakfast service window")
agendaState.basket = 1
agendaState.lastMeals = [agendaBreakfast.id: agendaToday]
agendaState.lastWashDays = [agendaMorning.id: agendaToday]
agendaEntries = c.agenda(at: agendaDate, state: agendaState)
check(agendaEntries.first { $0.title == agendaBreakfast.name }?.phase == .completed && agendaEntries.first { $0.title == agendaBreakfast.name }?.detail.contains(c.journal.crop.name) == true, "agenda shows real breakfast and garden dish")
check(agendaEntries.first { $0.id.hasPrefix("wash/morning/") }?.phase == .completed, "completed hygiene slot remains marked after its window")
let noonAgenda = c.agenda(at: at(2027,1,6,15), state: agendaState)
check(noonAgenda.first { $0.title == agendaBreakfast.name }?.phase == .past, "yesterday's meal does not mark today's slot done")
var nightConfig = c
nightConfig.dailyLife.meals[0].startMinute = 23 * 60
nightConfig.dailyLife.meals[0].endMinute = 60
let midnightEntries = nightConfig.agenda(at: at(2027,1,6,0,15), state: PetState(nightConfig, now: at(2027,1,6))).filter { $0.title == nightConfig.dailyLife.meals[0].name }
check(midnightEntries.count == 2 && midnightEntries.first?.phase == .available && midnightEntries.last?.phase == .upcoming && midnightEntries.first?.id != midnightEntries.last?.id, "overnight meal distinguishes yesterday's active table from tonight's table")
let weekendStart = at(2027,1,9)
agendaState.lastLoungeWeekend = weekendStart
check(c.agenda(at: at(2027,1,10,12), state: agendaState).first { $0.kind == .lounge }?.phase == .completed, "Sunday agenda remembers Saturday lounge visit")
var jointTimer = JointFocus()
jointTimer.update(both: true, now: 0)
jointTimer.update(both: true, now: 8)
jointTimer.update(both: false, now: 12)
check(jointTimer.elapsed(at: 26) == 12, "single-person time is excluded from joint room total")
jointTimer.update(both: true, now: 29)
jointTimer.update(both: false, now: 32)
check(jointTimer.elapsed(at: 45) == 15 && !jointTimer.active, "joint study resumes from banked duration")
check(recapPick.visitorRect == nil, "no visitor leaves desktop clicks alone")
recapPick.visitorStudying = false
let visitorHit = recapPick.visitorRect!
check(visitorHit.minX >= 0 && visitorHit.maxX <= c.width && !visitorHit.contains(CGPoint(x: recapPick.x, y: 5)), "visitor target stays inside panel and away from pet center")
let postcardWeek = RecapCalendar.week(of: at(2026,12,8), offset: 0, calendar: RecapCalendar.local)
var postcardDays = Array<RecapDay?>(repeating: nil, count: postcardWeek.count)
postcardDays[1] = RecapDay(focusSeconds: 34, tasks: 2, harvests: 1, workouts: ["肩推": 3])
let postcardFolder = source.deletingLastPathComponent().appendingPathComponent("Chihuahua")
let postcardDog = GrowingSprite(resourceDirectory: postcardFolder).image(action: "idle", physique: 1.5)
check(postcardDog != nil, "postcard uses current interpolated chihuahua")
let postcardWithDog = try MainActor.assumeIsolated {
  try WeekPostcard(week: postcardWeek, days: postcardDays, dog: postcardDog).png(pixelWidth: c.recap.postcardPixels)
}
let postcardWithoutDog = try MainActor.assumeIsolated {
  try WeekPostcard(week: postcardWeek, days: postcardDays, dog: nil).png(pixelWidth: c.recap.postcardPixels)
}
let postcardBitmap = NSBitmapImageRep(data: postcardWithDog)
check(postcardBitmap?.pixelsWide == c.recap.postcardPixels && (postcardBitmap?.pixelsHigh ?? 0) > 0, "exported PNG has configured resolution")
check(NSBitmapImageRep(data: postcardWithoutDog) != nil && postcardWithoutDog != postcardWithDog, "card stays usable with missing artwork")
check(RecapDay.minutesLabel(34) == "<1" && RecapDay.minutesLabel(0) == "0", "postcard distinguishes short sessions and zero")
if let url = ProcessInfo.processInfo.environment["STUDYBUDDY_TEST_POSTCARD"] {
  try postcardWithDog.write(to: URL(fileURLWithPath: url), options: .atomic)
}
func pumpMain(until condition: () -> Bool) -> Bool {
  let deadline = Date().addingTimeInterval(4)
  while !condition() && Date() < deadline {
    RunLoop.main.run(until: Date().addingTimeInterval(0.015))
  }
  return condition()
}
let phoneTestSuite = "StudyBuddy-Tests-" + UUID().uuidString
let phoneDefaults = UserDefaults(suiteName: phoneTestSuite)!
defer { phoneDefaults.removePersistentDomain(forName: phoneTestSuite) }
let writerQueue = OperationQueue()
writerQueue.isSuspended = true
let phoneLinkTest = PhoneLink(defaults: phoneDefaults, queue: writerQueue, usb: USBSceneShare(folder: dir, device: nil))
let unusedPath = dir.appendingPathComponent("unused-phone.json")
let linkedPath = dir.appendingPathComponent("linked-phone.json")
phoneLinkTest.connect(unusedPath, buddy: recapPick)
phoneLinkTest.connect(linkedPath, buddy: recapPick)
phoneLinkTest.setWeek(true, buddy: recapPick)
phoneLinkTest.setWeek(false, buddy: recapPick)
check(!FileManager.default.fileExists(atPath: linkedPath.path), "slow phone export does not block Mac UI")
writerQueue.isSuspended = false
check(pumpMain { phoneLinkTest.lastWritten != nil || phoneLinkTest.issue != nil } && phoneLinkTest.issue == nil,
      "coordinated phone snapshot write succeeds")
let firstWritten = phoneLinkTest.lastWritten
let readLinkData = try Data(contentsOf: linkedPath)
let readLinkSnapshot = try JSONDecoder().decode(CompanionSnapshot.self, from: readLinkData).checked()
var expectedLinkValues = recapPick.phoneValues(shareWeek: false)
expectedLinkValues.scene = readLinkSnapshot.values.scene
check(expectedLinkValues.scene != nil && readLinkSnapshot.values == expectedLinkValues && !FileManager.default.fileExists(atPath: unusedPath.path),
      "pending source change and week opt-out only write the latest destination and values")
phoneLinkTest.write(recapPick)
check(writerQueue.operationCount == 0 && phoneLinkTest.lastWritten == firstWritten, "identical phone values skip disk writes")
try FileManager.default.removeItem(at: linkedPath)
phoneLinkTest.write(recapPick, force: true)
check(pumpMain { phoneLinkTest.lastWritten != firstWritten } && FileManager.default.fileExists(atPath: linkedPath.path),
      "manual phone refresh restores the file even if values match")
let absentParent = dir.appendingPathComponent("initially-unavailable")
let retryPath = absentParent.appendingPathComponent("phone.json")
try Data().write(to: absentParent)
phoneLinkTest.connect(retryPath, buddy: recapPick)
check(pumpMain { phoneLinkTest.issue != nil }, "unavailable phone destination reports a write issue")
try FileManager.default.removeItem(at: absentParent)
try FileManager.default.createDirectory(at: absentParent, withIntermediateDirectories: true)
phoneLinkTest.write(recapPick)
check(pumpMain { phoneLinkTest.lastWritten != nil && phoneLinkTest.issue == nil }, "phone link retries an unchanged snapshot after failure")
writerQueue.isSuspended = true
phoneLinkTest.connect(unusedPath, buddy: recapPick)
phoneLinkTest.disconnect()
writerQueue.isSuspended = false
writerQueue.waitUntilAllOperationsAreFinished()
check(phoneLinkTest.destination == nil && phoneLinkTest.lastWritten == nil && !FileManager.default.fileExists(atPath: unusedPath.path),
      "disconnect cancels queued writes and clears stale status")
let revokedLink = try JSONSerialization.jsonObject(with: Data(contentsOf: linkedPath)) as? [String: Any]
check(revokedLink?["format"] as? String == "StudyBuddy.snapshot.unlinked.v1" && revokedLink?["values"] == nil,
      "switching destinations revokes only previously published content")
let userReplaced = dir.appendingPathComponent("replaced-phone.json")
phoneLinkTest.connect(userReplaced, buddy: recapPick)
check(pumpMain { phoneLinkTest.lastWritten != nil }, "write a snapshot before testing unlink")
let otherDocument = Data(#"{"unrelated":"temporary user document"}"#.utf8)
try otherDocument.write(to: userReplaced, options: .atomic)
phoneLinkTest.disconnect()
writerQueue.waitUntilAllOperationsAreFinished()
let keptDocument = try Data(contentsOf: userReplaced)
check(keptDocument == otherDocument, "disconnect preserves a document replaced by the user")
phoneLinkTest.connect(userReplaced, buddy: recapPick)
check(pumpMain { phoneLinkTest.lastWritten != nil }, "reconnect previously used destination")
try FileManager.default.removeItem(at: userReplaced)
phoneLinkTest.disconnect()
writerQueue.waitUntilAllOperationsAreFinished()
check(!FileManager.default.fileExists(atPath: userReplaced.path), "disconnect never recreates a removed file")
var localMealCalendar = Calendar(identifier: .gregorian)
localMealCalendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
var overlappingMeals = nightConfig.dailyLife
var extraMeal = overlappingMeals.meals[0]
extraMeal.id = "overlap"
extraMeal.startMinute = 30
extraMeal.endMinute = 90
overlappingMeals.meals.append(extraMeal)
let clockCases = [DateComponents(year: 2027, month: 3, day: 14), DateComponents(year: 2027, month: 11, day: 7)]
for (index, parts) in clockCases.enumerated() {
  let day = localMealCalendar.date(from: parts)!
  let end = localMealCalendar.date(byAdding: .day, value: 1, to: day)!
  var minute = day, consistent = true
  while minute < end {
    let expected = overlappingMeals.meals.first { $0.occurrence(at: minute, calendar: localMealCalendar) != nil }
    if overlappingMeals.meal(at: minute, calendar: localMealCalendar)?.id != expected?.id { consistent = false; break }
    minute = minute.addingTimeInterval(60)
  }
  check(consistent, "buffet lookup matches overnight and overlapping slots at DST transition " + String(index))
}
let offlineFolder = dir.appendingPathComponent("offline-muse")
let offlinePet = try Buddy(c, directory: offlineFolder)
let offlineService = RemindersService(offlinePet)
let offlineFile = offlineFolder.appendingPathComponent("StudyBuddy.tasks.json")
let offlineBinding = ["list": c.listID ?? "", "name": c.listName, "path": offlineFile.path]
offlineService.museFile = offlineBinding
let omittedItem = MusePlan.Item(id: UUID(), revision: 1, title: "Removed test item", due: nil, completed: false)
func writeOfflinePlan(_ items: [MusePlan.Item]) throws {
  struct Plan: Encodable { let format = "StudyBuddy.Muse.v1"; let tasks: [MusePlan.Item] }
  try Disk.save(Plan(tasks: items), to: offlineFile)
}
func pollOfflineFixture(_ source: RemindersService) -> Bool {
  source.readMirror(offlineFile, binding: offlineBinding)
  return pumpMain { !source.importingPlan }
}
try writeOfflinePlan([omittedItem, item1])
check(pollOfflineFixture(offlineService) && offlineService.museItems == [omittedItem, item1], "Muse stores the most recent valid order")
try writeOfflinePlan([completed])
check(pollOfflineFixture(offlineService) && offlineService.museItems == [completed], "valid export removes omitted item from cached list")
let beforeOfflineNotes = offlinePet.state.notes?.count
try FileManager.default.removeItem(at: offlineFile)
let offlineReload = try Buddy(c, directory: offlineFolder)
let afterRestart = RemindersService(offlineReload)
afterRestart.museFile = offlineBinding
afterRestart.restoreMirror(path: offlineFile.path + ".other")
check(afterRestart.museItems.isEmpty, "another Muse file cannot see the previous file's tasks")
afterRestart.restoreMirror(path: offlineFile.path)
check(afterRestart.museItems == [completed] && afterRestart.museExportDate != nil, "cold start restores the exact accepted list and timestamp")
check(pollOfflineFixture(afterRestart) && afterRestart.museStatus.contains("上次成功") && afterRestart.museItems == [completed],
      "offline startup clearly labels cached Muse data")
try Data("invalid".utf8).write(to: offlineFile)
check(pollOfflineFixture(afterRestart) && afterRestart.museItems == [completed] && afterRestart.museStatus.contains("上次成功"),
      "partial export cannot erase the last accepted list")
try writeOfflinePlan([])
check(pollOfflineFixture(afterRestart) && afterRestart.museItems.isEmpty && afterRestart.museStatus == "已連結 Muse 空間",
      "valid empty Muse export clears prior items and restores live connection")
let emptyOfflinePet = try Buddy(c, directory: offlineFolder)
check(emptyOfflinePet.state.lastMuseList?.ids == [] && emptyOfflinePet.state.notes?.count == beforeOfflineNotes,
      "empty Muse export stays empty on restart without extra snacks")
// This executable has no bundled character assets. ExerciseView must draw both poses itself.
let missingHead = Bundle.main.url(forResource: "exercise_head", withExtension: "png") == nil
check(missingHead, "exercise fallback verification has no bundled character head")
let fallbackFrames: [(Data, Data, Bool)] = MainActor.assumeIsolated {
  c.dailyLife.exercises.compactMap { routine in
    @MainActor func render(_ phase: Double) -> (Data, Bool)? {
      let renderer = ImageRenderer(content: ExerciseView(move: routine.move, phase: phase, physique: 1, kit: nil)
        .frame(width: 154, height: 112))
      guard let image = renderer.cgImage else { return nil }
      let rep = NSBitmapImageRep(cgImage: image)
      guard let data = rep.representation(using: .png, properties: [:]) else { return nil }
      var clearEdges = true
      for x in 0..<rep.pixelsWide {
        for y in [0, rep.pixelsHigh - 1] where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0 {
          clearEdges = false
        }
      }
      for y in 0..<rep.pixelsHigh {
        for x in [0, rep.pixelsWide - 1] where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0 {
          clearEdges = false
        }
      }
      return (data, clearEdges)
    }
    guard let lower = render(0), let upper = render(0.5) else { return nil }
    return (lower.0, upper.0, lower.1 && upper.1)
  }
}
check(fallbackFrames.count == c.dailyLife.exercises.count && fallbackFrames.allSatisfy { $0.0 != $0.1 }, "every exercise animates without PNG assets")
check(fallbackFrames.allSatisfy { $0.2 }, "placeholder ears, paws and equipment fit the full exercise frame")
var resetFixture = offlinePet.state
let priorCache = resetFixture.lastMuseList
let priorFed = resetFixture.fed
resetFixture.xp = c.maximum
resetFixture.knownLists.insert("fixture-list")
resetFixture.resetPet(c, now: at(2026,12,9))
check(resetFixture.xp == 0 && resetFixture.notes == nil && resetFixture.knownLists.contains("fixture-list"),
      "confirmed pet reset clears growth and journal while preserving linked lists")
check(resetFixture.lastMuseList == priorCache && resetFixture.fed == priorFed && priorCache?.ids == [completed.id] && resetFixture.museHistory == offlinePet.state.museHistory,
      "confirmed pet reset preserves Muse revisions and last visible cache")
check(donePlan.observe(state: &resetFixture, source: offlineFile.path).rewards.isEmpty, "reset cannot trigger another snack for the same Muse completion")
let sleepyPet = try Buddy(c, directory: dir.appendingPathComponent("idle-fps"))
sleepyPet.activity = .idle
check(sleepyPet.action == "sleep" && sleepyPet.animationFPS == min(c.idleFPS, c.fps), "sleeping pet uses the configured resting frame rate")
sleepyPet.patHead()
check(sleepyPet.animationFPS == c.fps, "petting immediately restores smooth heart animation")
sleepyPet.heartUntil = .distantPast
sleepyPet.preview(0)
check(sleepyPet.animationFPS == c.fps, "workout preview stays smooth when the user is idle")
sleepyPet.previewIndex = nil
sleepyPet.activity = .neutral
check(sleepyPet.animationFPS == c.fps, "ordinary desktop activity keeps the configured full frame rate")
let migrationURL = dir.appendingPathComponent("old-installation/config.json")
let freshConfig = try Disk.loadConfig(at: migrationURL, defaults: source)
check(freshConfig.museAppBundleID == c.museAppBundleID && freshConfig.idleFPS == c.idleFPS,
      "fresh installation copies configurable Muse and rendering defaults")
let stockObject = try JSONSerialization.jsonObject(with: Data(contentsOf: source)) as! [String: Any]
var oldConfig = stockObject
oldConfig["study"] = ["My project", "ChatGPT"]
oldConfig["fps"] = 24
oldConfig["privateCustomLabel"] = "keep this setting"
for key in ["museAppBundleID", "idleFPS", "taskFocusMinutes", "recap", "weeklyLife", "journal", "musePollSeconds"] {
  oldConfig.removeValue(forKey: key)
}
var oldDaily = oldConfig["dailyLife"] as! [String: Any]
let oldDinner = (oldDaily.removeValue(forKey: "meals") as! [[String: Any]]).first { ($0["id"] as? String) == "dinner" }!
oldDaily.removeValue(forKey: "hygiene")
oldDaily["dinnerStartMinute"] = 1110
oldDaily["dinnerEndMinute"] = 1170
oldDaily["dishes"] = oldDinner["dishes"]
oldDaily["dinnerSatiety"] = 17
oldDaily.removeValue(forKey: "mealSatiety")
oldConfig["dailyLife"] = oldDaily
try JSONSerialization.data(withJSONObject: oldConfig).write(to: migrationURL)
let migratedConfig = try Disk.loadConfig(at: migrationURL, defaults: source)
let migratedDinner = migratedConfig.dailyLife.meals.first { $0.id == "dinner" }!
check(migratedConfig.study == ["My project", "ChatGPT"] && migratedConfig.fps == 24 && migratedConfig.idleFPS == c.idleFPS,
      "upgrading keeps personal activity terms and frame rate")
check(migratedDinner.startMinute == 1110 && migratedDinner.endMinute == 1170 && migratedConfig.dailyLife.mealSatiety == 17,
      "legacy dinner hours and reward survive addition of breakfast and lunch")
check(migratedConfig.dailyLife.meals.count == c.dailyLife.meals.count && migratedConfig.dailyLife.hygiene.schedule.count == c.dailyLife.hygiene.schedule.count,
      "legacy installation gains the current meal and hygiene schedules")
let migratedBytes = try Data(contentsOf: migrationURL)
let migratedObject = try JSONSerialization.jsonObject(with: migratedBytes) as! [String: Any]
check(migratedObject["privateCustomLabel"] as? String == "keep this setting", "migration preserves extra configuration keys")
_ = try Disk.loadConfig(at: migrationURL, defaults: nil)
let stableBytes = try Data(contentsOf: migrationURL)
check(stableBytes == migratedBytes, "current configuration can reopen without rewriting or needing bundled defaults")
var invalidMigration = oldConfig
invalidMigration["fps"] = 0
let invalidMigrationBytes = try JSONSerialization.data(withJSONObject: invalidMigration)
try invalidMigrationBytes.write(to: migrationURL)
check((try? Disk.loadConfig(at: migrationURL, defaults: source)) == nil, "invalid migration is rejected")
let unchangedInvalid = try Data(contentsOf: migrationURL)
check(unchangedInvalid == invalidMigrationBytes, "failed validation leaves the original configuration intact")
let dayStart = Calendar.current.startOfDay(for: StatEngine.day(Date(), c))
let shortDate = DateFormatter()
shortDate.locale = Locale(identifier: "en_US_POSIX")
shortDate.calendar = Calendar(identifier: .gregorian)
shortDate.timeZone = .current
shortDate.dateFormat = "yyyy-MM-dd"
let dueString = shortDate.string(from: dayStart)
let laterDay = Calendar.current.date(byAdding: .day, value: 1, to: dayStart)!
let futureOpen = MusePlan.Item(id: UUID(), revision: 1, title: "Tomorrow", due: shortDate.string(from: laterDay), completed: false)
let dueOpen = MusePlan.Item(id: UUID(), revision: 1, title: "Today", due: dueString, completed: false)
let earlyOpen = MusePlan.Item(id: UUID(), revision: 1, title: "Walk dog", due: nil, completed: false)
let walkDone = MusePlan.Item(id: earlyOpen.id, revision: 2, title: "Walk dog", due: nil, completed: true)
try writeOfflinePlan([dueOpen, futureOpen, earlyOpen])
check(pollOfflineFixture(afterRestart) && offlineReload.state.counts[dayStart] == DayCount(due: 1, done: 0)
      && offlineReload.state.counts[laterDay] == DayCount(due: 1, done: 0), "Muse counts scheduled tasks on their due dates with no Reminders grant")
try writeOfflinePlan([dueOpen, futureOpen, walkDone])
check(pollOfflineFixture(afterRestart) && offlineReload.state.counts[dayStart] == DayCount(due: 1, done: 1),
      "finishing an undated planned errand counts toward the observed productivity day")
let firstCompletionDate = afterRestart.museCompletionDates[walkDone.id.uuidString]
check(firstCompletionDate != nil && TaskScope.today.items(in: [walkDone], today: Date(), completedAt: afterRestart.museCompletionDates) == [walkDone],
      "today filter shows the completed undated task on its observed date")
try writeOfflinePlan([dueOpen, earlyOpen])
check(pollOfflineFixture(afterRestart) && afterRestart.museCompletionDates[walkDone.id.uuidString] == firstCompletionDate
      && offlineReload.state.counts[dayStart] == DayCount(due: 1, done: 1) && offlineReload.state.counts[laterDay] == nil,
      "old task revision cannot undo completion and removal clears only the omitted due task")
try writeOfflinePlan([walkDone])
check(pollOfflineFixture(afterRestart) && offlineReload.state.counts[dayStart] == DayCount(due: 0, done: 1),
      "removing a remaining deadline does not erase the separate undated completion")
var dailyGoalPet = offlineReload.state
var dailyGoalConfig = c
dailyGoalConfig.restDays = []
dailyGoalPet.studyMinutes = 0
StatEngine.closeDay(&dailyGoalPet, dailyGoalConfig)
check(dailyGoalPet.successes == 1, "one planned completion meets the daily goal when there are zero deadlines")
try Data("partial".utf8).write(to: offlineFile)
check(pollOfflineFixture(afterRestart) && offlineReload.state.counts[dayStart] == DayCount(due: 0, done: 1),
      "malformed snapshot keeps confirmed daily counts")
try writeOfflinePlan([])
check(pollOfflineFixture(afterRestart) && offlineReload.state.counts.isEmpty, "valid empty snapshot clears pending Muse goal counts")
try writeOfflinePlan([dueOpen, walkDone])
check(pollOfflineFixture(afterRestart) && offlineReload.state.museCountSource == offlineFile.path, "mirror owns the active task totals")
let switchList = EKCalendar(for: .reminder, eventStore: afterRestart.store)
let localCopy = EKReminder(eventStore: afterRestart.store)
localCopy.title = walkDone.title
localCopy.url = MusePlan.marker(walkDone)
localCopy.isCompleted = true
localCopy.completionDate = Date()
afterRestart.apply([localCopy], switchList)
check(offlineReload.state.counts[dayStart] == DayCount(due: 0, done: 1) && offlineReload.state.museCountSource == nil,
      "native Reminders replaces mirror totals and counts a shared completed task once")
afterRestart.ready = false
check(pollOfflineFixture(afterRestart) && offlineReload.state.counts[dayStart] == DayCount(due: 1, done: 1),
      "switching back to unchanged mirror bytes restores the correct source totals")
var beforeMorning: [Date: DayCount] = [:]
let afterMidnight = at(2027,1,6,1)
DayCount.record(due: at(2027,1,6), completed: afterMidnight, config: c, in: &beforeMorning)
check(beforeMorning[at(2027,1,5)] == DayCount(due: 0, done: 1) && beforeMorning[at(2027,1,6)] == DayCount(due: 1, done: 0),
      "deadline follows its civil date and a late-night completion belongs to the preceding productivity day")
check(baselineState.museCompletedAt?["room"]?.isEmpty == true,
      "existing completed tasks without timestamps never fabricate a completion day")
var fractionalGoalConfig = c
fractionalGoalConfig.taskRatio = 0.14
check(DayCount(due: 100).requiredCompletions(fractionalGoalConfig) == 14 && DayCount(due: 3).requiredCompletions(c) == 2 && DayCount().requiredCompletions(c) == 1,
      "display and settlement share the same rounded goal, including exact decimal thresholds")
let screenPet = try Buddy(c, directory: dir.appendingPathComponent("display-suspension"))
let sessionCenter = NotificationCenter()
let screenMonitor = ActivityMonitor(screenPet, center: sessionCenter)
let screenPanel = PetPanel(screenPet)
var availabilityEvents = 0
var resumedSync = 0
screenMonitor.onAvailabilityChange = {
  availabilityEvents += 1
  screenPanel.setDisplayPaused(screenMonitor.suspended)
}
screenPet.requestSync = { resumedSync += 1; screenPet.finishSync() }
screenPanel.orderFrontRegardless()
screenPet.offline = false
screenPet.activity = .study
screenPet.updateFocus(studying: true)
screenPet.taskCompanion.begin(id: "fixture", title: "errand", minutes: 10, now: screenPet.uptime, activity: .study)
screenPet.wateringSince = Date()
sessionCenter.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
check(screenMonitor.suspended && screenPet.offline && screenPet.focus.start == nil && screenPet.taskCompanion.start == nil,
      "display sleep interrupts the workout and banks the named task immediately")
check(screenPanel.tick == nil && screenPet.displayPaused && screenPet.wateringSince == nil && screenPanel.isVisible,
      "display sleep pauses motion, animation and watering while preserving visibility")
sessionCenter.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
sessionCenter.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
sessionCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
sessionCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
sessionCenter.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
check(availabilityEvents == 1 && resumedSync == 0 && screenMonitor.suspended,
      "overlapping display, machine and switched-user notifications cannot resume early")
screenMonitor.sample()
check(screenPet.taskCompanion.start == nil && screenPanel.tick == nil, "background sampling cannot resume the named task while the session is inactive")
sessionCenter.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
let resumedScreenTimer = screenPanel.tick
sessionCenter.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
check(!screenMonitor.suspended && !screenPet.displayPaused && resumedSync == 1 && availabilityEvents == 2 && resumedScreenTimer?.isValid == true && screenPanel.tick === resumedScreenTimer,
      "last wake resumes the visible pet and source sync once")
screenPanel.orderOut(nil)
sessionCenter.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
sessionCenter.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
check(!screenPanel.isVisible && screenPanel.tick == nil && !screenPet.displayPaused, "display wake respects a manually hidden pet")
screenMonitor.onAvailabilityChange = nil
screenPet.requestSync = nil
// Exercise both deletion sources with unsaved fixtures and an isolated pet.
let deletePet = try Buddy(c, directory: dir.appendingPathComponent("delete"))
let deletes = RemindersService(deletePet)
let deleteList = EKCalendar(for: .reminder, eventStore: deletes.store)
deletes.selected = deleteList
let typo = EKReminder(eventStore: deletes.store)
typo.calendar = deleteList
typo.title = "Duplicate fixture"
typo.url = MusePlan.marker(item1)
let sameTitle = EKReminder(eventStore: deletes.store)
sameTitle.calendar = deleteList
sameTitle.title = typo.title
sameTitle.isCompleted = true
sameTitle.completionDate = Date()
deletes.apply([typo, sameTitle], deleteList)
let fedBeforeDeletion = deletePet.state.fed
deletePet.taskCompanion.begin(id: deletes.companionID(typo), title: typo.title, minutes: 20, now: 0, activity: .study)
check(!deletes.delete(typo, committing: { _ in throw CocoaError(.fileWriteNoPermission) })
      && deletes.openTasks.count == 1 && deletePet.taskCompanion.session != nil
      && deletePet.state.museRemovedByList == nil, "failed delete preserves the task and its timer")
check(deletes.delete(typo, committing: { check($0 === typo, "delete commits the selected identity") })
      && deletes.openTasks.isEmpty && deletes.completedTasks.count == 1
      && deletePet.taskCompanion.session == nil && !typo.isCompleted && deletePet.state.fed == fedBeforeDeletion,
      "pending delete cancels only its timer, preserves an identical title and awards no snack")
let replay = MusePlan(format: "StudyBuddy.Muse.v1", tasks: [item1])
let reloadDeletes = RemindersService(try Buddy(c, directory: dir.appendingPathComponent("delete")))
check(try reloadDeletes.visiblePlan(replay, path: "fixture", list: deleteList.calendarIdentifier).changes(in: []).isEmpty,
      "reimport after restart cannot recreate a deleted Muse reminder")
check(reloadDeletes.visiblePlan(replay, path: "fixture", list: "another-list").tasks.count == 1,
      "a native deletion is scoped to its Reminders list")
check(deletes.delete(sameTitle, committing: { _ in }) && deletes.completedTasks.isEmpty && deletes.rows.isEmpty,
      "already checked tasks can also be deleted")
deletes.apply([], deleteList)
check(deletePet.state.counts.isEmpty && deletePet.state.fed == fedBeforeDeletion, "refresh removes deleted contributions without another reward")
afterRestart.ready = false
try writeOfflinePlan([walkDone, omittedItem])
check(pollOfflineFixture(afterRestart), "load a read-only export for removal")
let rewardsBeforeHide = offlineReload.state.fed
let sourceBytes = try Data(contentsOf: offlineFile)
afterRestart.removeMirrorItem(omittedItem, path: offlineFile.path)
let sourceAfterHide = try Data(contentsOf: offlineFile)
check(afterRestart.museItems == [walkDone] && sourceBytes == sourceAfterHide,
      "mirror removal preserves source bytes and other items")
let revived = MusePlan.Item(id: omittedItem.id, revision: 99, title: "Renamed fixture", due: nil, completed: true)
try writeOfflinePlan([revived, walkDone])
let hiddenRestart = RemindersService(try Buddy(c, directory: offlineFolder))
hiddenRestart.museFile = offlineBinding
hiddenRestart.restoreMirror(path: offlineFile.path)
check(hiddenRestart.museItems == [walkDone] && pollOfflineFixture(hiddenRestart) && hiddenRestart.museItems == [walkDone]
      && hiddenRestart.b.state.fed == rewardsBeforeHide, "hidden export survives restart and newer revisions without a snack")
let edgePanel = PetPanel(deletePet)
edgePanel.orderFrontRegardless()
let edgePopover = PetPopover()
edgePopover.contentViewController = NSHostingController(rootView: TaskPanelView(service: deletes))
let workArea = edgePanel.screen!.visibleFrame
let fixtureRows = (0..<4).map { index in
  let row = EKReminder(eventStore: deletes.store)
  row.title = String(repeating: "螢幕邊界測試", count: 8) + String(index)
  row.isCompleted = true
  return row
}
deletes.rows = fixtureRows
edgePopover.animates = true
for (right, top) in [(false, false), (true, false), (false, true), (true, true)] {
  edgePanel.setFrameOrigin(NSPoint(x: right ? workArea.maxX - edgePanel.frame.width : workArea.minX,
                                   y: top ? workArea.maxY - edgePanel.frame.height : workArea.minY))
  let edgeX = right ? edgePanel.frame.width - 1 : 1
  MainActor.assumeIsolated {
    edgePopover.show(above: NSPoint(x: edgeX, y: c.petSize), in: edgePanel.contentView!, margin: c.margin)
  }
  RunLoop.main.run(until: Date().addingTimeInterval(0.45))
  deletes.message = right ? "A synthetic status change after opening the panel." : ""
  RunLoop.main.run(until: Date().addingTimeInterval(0.3))
  let popFrame = edgePopover.contentViewController?.view.window?.frame ?? .zero
  let corner = (top ? "upper " : "lower ") + (right ? "right" : "left")
  check(edgePopover.isShown && workArea.contains(popFrame),
        "native task popover at " + corner + " fits " + String(describing: workArea) + " with frame " + String(describing: popFrame))
  edgePopover.close()
  RunLoop.main.run(until: Date().addingTimeInterval(0.3))
}
edgePanel.orderOut(nil)
let otherDisplay = NSRect(x: -1440, y: -100, width: 1440, height: 900)
let topCorner = PetPopoverPlacement.anchor(above: NSPoint(x: -1, y: 780),
                                           content: NSSize(width: 360, height: 460), in: otherDisplay, margin: c.margin)
check(topCorner.edge == .minY && topCorner.point.x <= otherDisplay.maxX - 180,
      "top corner of a left-hand display opens inward and below the pet")
let requestedMinutes = [10, 20, 30, 40, 50, 60]
check(c.taskFocusMinutes == requestedMinutes, "the requested durations are loaded from the bundled configuration")
for minutes in requestedMinutes {
  let focus = TaskCompanion()
  focus.begin(id: "fixture", title: "Fixture", minutes: minutes, now: 0, activity: .study)
  let label = MainActor.assumeIsolated { SessionChoice.duration(minutes) }
  check(focus.session?.goalSeconds == Double(minutes * 60) && label == (minutes == 60 ? "1 小時" : String(minutes) + " 分鐘"),
        "menu duration and actual timer agree for " + label)
}
for oldChoice in [[10, 20, 40], [20, 30, 40, 50, 60], [15, 25]] {
  var stored = stockObject
  stored.removeValue(forKey: "focusPresetVersion")
  stored["taskFocusMinutes"] = oldChoice
  try JSONSerialization.data(withJSONObject: stored).write(to: migrationURL)
  let upgraded = try Disk.loadConfig(at: migrationURL, defaults: source)
  check(upgraded.taskFocusMinutes == (oldChoice == [15, 25] ? oldChoice : requestedMinutes),
        "preset migration replaces stock values and preserves customized durations")
}
let startMoment = at(2026, 12, 31, 23).addingTimeInterval(59 * 60)
check(TaskStart.components(startMoment).date == startMoment && TaskStart.components(startMoment).calendar?.identifier == .gregorian,
      "Apple start components round-trip month, day, hour and minute with a Gregorian calendar")
let scheduleFixture = RemindersService(try Buddy(c, directory: dir.appendingPathComponent("schedules")))
scheduleFixture.museItems = [item1]
let scheduleID = MusePlan.rewardKey(item1.id)
check(scheduleFixture.scheduleMirror(item1, for: startMoment), "read-only Muse task accepts a local start time")
check(try Buddy(c, directory: dir.appendingPathComponent("schedules")).state.taskStarts?[scheduleID]?.date == startMoment,
      "chosen date and minute survive reopening the saved pet")
let startMap = scheduleFixture.b.state.taskStarts!
check(TaskScope.today.items(in: [item1], today: at(2026, 12, 30), starts: startMap).isEmpty &&
      TaskScope.today.items(in: [item1], today: at(2026, 12, 31), starts: startMap).count == 1,
      "future task first appears in Today on its scheduled calendar day")
scheduleFixture.announceTaskStarts(at: startMoment.addingTimeInterval(-1))
check(scheduleFixture.b.bubble.isEmpty, "scheduled companion prompt waits for the chosen minute")
scheduleFixture.announceTaskStarts(at: startMoment)
check(scheduleFixture.b.bubble.contains(item1.title) && scheduleFixture.b.taskCompanion.session == nil && scheduleFixture.b.state.fed.isEmpty,
      "start prompt appears without starting the companion timer or completing the task")
scheduleFixture.b.bubble = ""
scheduleFixture.announceTaskStarts(at: startMoment.addingTimeInterval(60))
check(scheduleFixture.b.bubble.isEmpty && scheduleFixture.b.state.taskStarts?[scheduleID]?.announced == true,
      "a scheduled task is announced once")
check(scheduleFixture.scheduleMirror(item1, for: nil) && scheduleFixture.b.state.taskStarts?[scheduleID] == nil,
      "clearing the start removes only the local schedule")
let localFolder = dir.appendingPathComponent("local-scheduled-todo")
let localModel = RemindersService(try Buddy(c, directory: localFolder))
let localNow = Date()
let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: localNow)!
localModel.addLocal("Local appointment", start: tomorrow, now: localNow)
let localReload = RemindersService(try Buddy(c, directory: localFolder))
let localItem = localReload.localItems(in: .open)[0]
check(localReload.localItems(in: .today, now: localNow).isEmpty && localReload.localItems(in: .today, now: tomorrow).count == 1,
      "a locally scheduled task survives restart and appears on its planned day")
check(localReload.scheduleLocal(localItem, for: localNow) && localReload.localItems(in: .today, now: localNow).count == 1,
      "editing a local start moves it between days")
localReload.ready = true
check(localReload.localItems(in: .open).count == 1, "local schedule remains visible when Reminders becomes available")
let localGoalDay = StatEngine.day(localNow, c)
localReload.toggleLocal(localItem, now: localNow)
check(localReload.localItems(in: .completed).count == 1 && localReload.b.state.taskCounts(on: localGoalDay, config: c).done == 1,
      "local completion contributes once to the same productivity goal")
localReload.toggleLocal(localItem, now: localNow)
localReload.toggleLocal(localItem, now: localNow)
check(localReload.b.state.fed == [localItem.key], "checking a local task twice cannot give a second snack")
localReload.deleteLocal(localItem)
check(localReload.localItems(in: .completed).isEmpty && localReload.b.state.taskStarts?[localItem.key] == nil
      && localReload.b.state.taskCounts(on: localGoalDay, config: c).done == 0,
      "deleting a local task also removes its scheduled prompt and daily contribution")
let dateOnly = EKReminder(eventStore: scheduleFixture.store)
let midnightParts = TaskStart.components(at(2026, 12, 9))
dateOnly.dueDateComponents = DateComponents(year: 2026, month: 12, day: 9)
dateOnly.startDateComponents = midnightParts
check(scheduleFixture.startDate(dateOnly) == nil, "date-only source does not invent a midnight appointment")
scheduleFixture.b.state.taskStarts = [scheduleFixture.companionID(dateOnly): TaskStart(date: midnightParts.date!)]
check(scheduleFixture.startDate(dateOnly) == midnightParts.date, "explicit midnight appointments are preserved")
print("\(passed) checks passed")
