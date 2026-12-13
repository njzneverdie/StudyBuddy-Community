import AppKit
import EventKit
import Foundation

var checks = 0
func check(_ value: Bool, _ description: String) {
  precondition(value, description)
  checks += 1
}
var calendar = Calendar(identifier: .gregorian)
calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
  calendar.date(from: .init(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
}
func night(_ date: Date, _ start: Int = 22, _ end: Int = 8) -> Int? {
  BedtimeClock.night(at: date, start: start, end: end, calendar: calendar)
}
check(night(date(8, 21, 59)) == nil, "daytime has no blanket")
check(night(date(8, 22)) == 20261209 && night(date(9, 0)) == 20261209, "one night spans midnight")
check(night(date(9, 7, 59)) == 20261209 && night(date(9, 8)) == nil, "wake boundary is exclusive")
check(night(date(9, 1), 1, 9) == 20261209 && night(date(8, 23), 1, 9) == nil, "default early morning sleep")
let spring = calendar.date(from: .init(year: 2026, month: 3, day: 8, hour: 3))!
let fall = calendar.date(from: .init(year: 2026, month: 11, day: 1, hour: 1, minute: 30))!
check(night(spring) == 20260308 && night(fall) == 20261101 && night(fall.addingTimeInterval(3600)) == 20261101, "DST does not create duplicate nights")
check(BedtimeClock.morning(at: spring, end: 2, minutes: 60, calendar: calendar) == 20260308, "a skipped wake hour resolves forward")
check(BedtimeClock.morning(at: date(9, 8), end: 8, minutes: 90, calendar: calendar) == 20261209
      && BedtimeClock.morning(at: date(9, 9, 30), end: 8, minutes: 90, calendar: calendar) == nil, "configured wake window ends exactly")

let file = URL(fileURLWithPath: CommandLine.arguments[1])
let tmp = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
let oldURL = tmp.appendingPathComponent("config.json")
var old = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
old.removeValue(forKey: "bedtime")
old["sleepStart"] = 22
old["sleepEnd"] = 8
try JSONSerialization.data(withJSONObject: old).write(to: oldURL)
var c = try Disk.loadConfig(at: oldURL, defaults: file)
check(c.sleepStart == 22 && c.sleepEnd == 8 && c.bedtime.valid, "old config migrates without overwriting sleep hours")
c.dailyLife.meals = []
let buddy = try Buddy(c, directory: tmp)
buddy.offline = false
let evening = date(8, 22), waking = date(9, 8)
check(buddy.bedtimeScene(at: evening, calendar: calendar) == .offered, "blanket is available before tuck")
buddy.activity = .study
check(buddy.bedtimeScene(at: evening, calendar: calendar) == .quietSleep && !buddy.tuckBlanket(at: evening, calendar: calendar)
      && buddy.bubble.isEmpty, "no bedtime prompt or sound during focus")
buddy.activity = .neutral
check(buddy.tuckBlanket(at: evening, calendar: calendar), "tap tucks blanket")
check(buddy.bedtimeScene(at: date(9, 2), calendar: calendar) == .covered && !buddy.tuckBlanket(at: date(9, 2), calendar: calendar), "only one tuck per night")
buddy.record("🍪", "private yesterday", at: date(7, 16))
buddy.record("🍓", "private activity name", at: date(8, 12))
buddy.record("secret symbol", "secret title", at: date(8, 17))
buddy.record("🍽️", "today", at: date(9, 1))
buddy.persist()
let again = try Buddy(c, directory: tmp)
check(again.bedtimeScene(at: date(9, 7), calendar: calendar) == .covered, "tucked blanket survives relaunch")
again.activity = .study
check(!again.tellMorningDream(at: waking, calendar: calendar) && again.state.dreamToldNight == nil, "wait for first nonfocus tap")
again.activity = .neutral
check(again.tellMorningDream(at: waking, calendar: calendar) && again.bubble == c.bedtime.dreams["🍓"], "yesterday's known symbol alone chooses dream")
check(!again.tellMorningDream(at: waking, calendar: calendar), "dream cannot repeat")
let afterDream = try Buddy(c, directory: tmp)
check(!afterDream.tellMorningDream(at: waking, calendar: calendar), "spoken dream survives relaunch")
check(afterDream.tuckBlanket(at: date(9, 22), calendar: calendar), "next night is available")
check(!afterDream.tellMorningDream(at: date(11, 8), calendar: calendar), "missed morning does not replay")
check(BedtimeClock.dream(on: waking, notes: [], settings: c.bedtime, calendar: calendar) == c.bedtime.genericDream
      && BedtimeClock.dream(on: waking, notes: [.init(date: date(8, 18), symbol: "private", text: "secret")], settings: c.bedtime, calendar: calendar) == c.bedtime.genericDream, "unknown or missing symbols use generic dream")
var state = try JSONSerialization.jsonObject(with: JSONEncoder().encode(afterDream.state)) as! [String: Any]
state.removeValue(forKey: "blanketNight")
state.removeValue(forKey: "dreamToldNight")
let decoded = try JSONDecoder().decode(PetState.self, from: JSONSerialization.data(withJSONObject: state))
check(decoded.blanketNight == nil && decoded.dreamToldNight == nil, "existing saves decode")

// Use the actual app clock for the interaction path and widget scene export.
let live = Date(), hour = RecapCalendar.local.component(.hour, from: live)
afterDream.c.sleepStart = hour
afterDream.c.sleepEnd = (hour + 1) % 24
afterDream.state.blanketNight = nil
afterDream.offline = false
for center in [c.petSize / 2, c.width - c.petSize / 2] {
  afterDream.x = center
  let pet = CGRect(x: center - c.petSize / 2, y: 0, width: c.petSize, height: c.petSize)
  let hit = afterDream.bedtimeBlanketHitRect(at: live)!
  check(hit.width > 0 && hit.height > 0 && !pet.contains(CGPoint(x: hit.midX, y: hit.midY))
        && CGRect(x: 0, y: 0, width: c.width, height: c.height).contains(hit),
        "folded blanket has its own visible click target at either edge")
}
check(afterDream.tuckBlanket(at: live) && afterDream.bedtimeBlanketHitRect(at: live) == nil,
      "folded blanket click target clears after tucking")
check(afterDream.displayedAction(at: live) == "sleep" && afterDream.phoneScene(at: live).frames.first?.action == .sleep,
      "tucked sleep is shared as the current pet action")
check(!afterDream.canDoHobby(at: live, visible: true) && afterDream.canDoHobby(at: live, visible: true, preview: true),
      "tucking suppresses spontaneous play and still allows manual previews")
afterDream.phoneReaction = PhoneReaction(at: live, angrySeconds: 30, tiredSeconds: 30)
check(afterDream.bedtimeScene(at: live) == .awake && afterDream.displayedAction(at: live) == "angry",
      "phone distraction is still visible during tucked sleep")
// Exercise real in-process panel events without moving the pointer or opening the installed app.
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let panel = PetPanel(afterDream)
panel.isReleasedWhenClosed = false
var dogClicks = 0, visitorClicks = 0
panel.onClick = { dogClicks += 1 }
panel.onVisit = { visitorClicks += 1 }
func click(_ point: CGPoint) {
  for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
    panel.sendEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                      windowNumber: panel.windowNumber, context: nil, eventNumber: 1,
                                      clickCount: 1, pressure: 1)!)
  }
}
afterDream.phoneReaction = nil
afterDream.visitorStudying = true
for center in [c.petSize / 2, c.width / 2, c.width - c.petSize / 2] {
  afterDream.x = center
  afterDream.state.blanketNight = nil
  let folded = afterDream.bedtimeBlanketHitRect(at: Date())!
  let guest = afterDream.visitorRect!
  check(guest.intersection(folded).width <= 0 || guest.intersection(folded).height <= 0,
        "folded blanket and guest occupy separate visible space")
  let visits = visitorClicks, clicks = dogClicks
  click(.init(x: guest.midX, y: guest.midY))
  check(visitorClicks == visits + 1 && afterDream.state.blanketNight == nil, "guest still receives its own tap")
  click(.init(x: afterDream.x, y: c.petSize / 2))
  check(dogClicks == clicks + 1 && afterDream.state.blanketNight == nil, "pet still opens tasks during a visit")
  click(.init(x: folded.midX, y: folded.midY))
  check(afterDream.state.blanketNight != nil && visitorClicks == visits + 1 && dogClicks == clicks + 1,
        "tapping the displayed fold tucks the pet, even with a visitor")
}
afterDream.state.blanketNight = nil
afterDream.c.width = c.petSize * 2
afterDream.x = c.petSize / 2
let raised = afterDream.bedtimeBlanketHitRect(at: Date())!
check(raised.minY >= afterDream.visitorRect!.maxY && raised.maxY <= afterDream.c.height,
      "on a crowded narrow floor the folded blanket moves above the guest")
let visitCount = visitorClicks
click(.init(x: raised.midX, y: raised.midY))
check(afterDream.state.blanketNight != nil && visitorClicks == visitCount,
      "the raised fold receives the click in the narrow fallback")
afterDream.c.width = c.width
let service = RemindersService(afterDream)
MainActor.assumeIsolated {
  let delegate = AppDelegate()
  delegate.service = service
  let dream = c.bedtime.genericDream
  service.presentMorningDream(dream, on: .popover, alreadyOpen: false)
  service.message = "transient refresh status"
  service.apply([], EKCalendar(for: .reminder, eventStore: service.store))
  check(service.message.isEmpty && service.morningDream(on: .popover) == dream && service.morningDream(on: .list) == nil,
        "an actual successful asynchronous refresh result never replaces the morning dream")
  service.presentMorningDream(nil, on: .popover, alreadyOpen: true)
  check(service.morningDream(on: .popover) == dream, "another click within the same open surface keeps its message")
  delegate.popoverWillClose(.init(name: NSPopover.willCloseNotification, object: delegate.tasks))
  service.presentMorningDream(nil, on: .popover, alreadyOpen: false)
  check(service.morningDream(on: .popover) == nil, "closing and reopening the tasks popover does not repeat the dream")
  let list = NSWindow(contentRect: .init(x: 0, y: 0, width: 120, height: 80),
                      styleMask: [.titled, .closable], backing: .buffered, defer: true)
  list.isReleasedWhenClosed = false
  delegate.listWindow = list
  list.delegate = delegate
  service.presentMorningDream(dream, on: .list, alreadyOpen: true)
  delegate.popoverWillClose(.init(name: NSPopover.willCloseNotification, object: delegate.tasks))
  service.apply([], EKCalendar(for: .reminder, eventStore: service.store))
  check(service.morningDream(on: .list) == dream && service.morningDream(on: .popover) == nil,
        "already-open standalone tasks retain the dream across refresh and an unrelated close callback")
  list.close()
  check(service.morningDream(on: .list) == nil, "closing the standalone NSWindow clears its own dream")
  service.presentMorningDream(nil, on: .list, alreadyOpen: false)
  check(service.morningDream(on: .list) == nil, "a later standalone presentation does not replay the dream")
}
print("PASS \(checks) bedtime checks")
