import AppKit

let source = URL(fileURLWithPath: CommandLine.arguments[1])
let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: dir) }
func check(_ ok: Bool, _ name: String) { precondition(ok, name); print("PASS", name) }
let data = try Data(contentsOf: source)
let configFile = dir.appendingPathComponent("config.json")
var old = try JSONSerialization.jsonObject(with: data) as! [String: Any]
old.removeValue(forKey: "tomorrowNote")
try JSONSerialization.data(withJSONObject: old).write(to: configFile)
let c = try Disk.loadConfig(at: configFile, defaults: source)
check(c.tomorrowNote.valid, "old configs adopt note settings")
var b = try Buddy(c, directory: dir)
var cal = Calendar(identifier: .gregorian)
cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
func day(_ month: Int, _ day: Int, hour: Int = 10) -> Date {
  cal.date(from: DateComponents(year: 2027, month: month, day: day, hour: hour))!
}
let eve = day(3, 13, hour: 23), morning = day(3, 14)
check(!b.putTomorrowNote("  ", replacing: nil), "blank notes rejected")
check(!b.putTomorrowNote(String(repeating: "🐕", count: c.tomorrowNote.characterLimit + 1), replacing: nil), "character limit enforced")
check(b.putTomorrowNote("  記得帶學生證  ", replacing: nil, at: eve, calendar: cal), "save creates local note")
let id = b.state.tomorrowNote!.id
check(b.state.tomorrowNote?.text == "記得帶學生證" && b.state.tomorrowNote?.dueDay == 20270314, "calendar day crosses spring DST")
check(!b.putTomorrowNote("replacement", replacing: nil, at: eve, calendar: cal), "a stale editor cannot replace a different note")
let secret = "private-note-do-not-export"
check(b.putTomorrowNote(secret, replacing: id, at: eve, calendar: cal), "edit preserves the original delivery day")
b = try Buddy(c, directory: dir)
check(b.state.tomorrowNote?.text == secret && b.state.tomorrowNote?.id == id, "waiting note survives restart")
b.updateTomorrowNote(focusing: true, at: eve, calendar: cal)
b.updateTomorrowNote(focusing: true, at: morning, calendar: cal)
check(b.state.tomorrowNote?.delivered == false, "continuous focus over midnight does not invent a new start")
b.updateTomorrowNote(focusing: false, at: morning, calendar: cal)
let later = day(3, 20)
b.updateTomorrowNote(focusing: false, at: later, calendar: cal)
check(b.state.tomorrowNote?.delivered == false && !b.acceptTomorrowNote(id), "multiple idle days retain the sealed note")
let tick = b.uptime
b.taskCompanion.begin(id: "test", title: "Planned work", minutes: 30, now: tick, activity: .neutral)
b.updateTomorrowNote(focusing: true, at: later, calendar: cal)
check(b.state.tomorrowNote?.delivered == true && b.taskCompanion.start == tick && b.taskCompanion.earned(at: tick + 8) == 8, "first eligible focus delivers without interrupting the active timer")
let first = b.state.tomorrowNote!
check(b.tomorrowNoteMouthRect?.contains(CGPoint(x: b.x + b.direction * c.petSize * c.tomorrowNote.mouthX,
                                                y: c.petSize * c.tomorrowNote.mouthY)) == true,
      "visible mouth letter and its hit target coincide")
check(!b.putTomorrowNote("changed", replacing: id), "delivered text cannot be overwritten by a stale editor")
check(!b.deferTomorrowNote(UUID(), at: later, calendar: cal) && !b.acceptTomorrowNote(UUID()), "stale receipt actions have no effect")
b = try Buddy(c, directory: dir)
check(b.state.tomorrowNote == first, "receipt can still be accepted after a restart")
b.closeTomorrowNoteReceipt(id)
b = try Buddy(c, directory: dir)
check(b.state.tomorrowNote?.receiptClosed == true && b.state.tomorrowNote?.delivered == true, "dismissal stays quiet across restarts and preserves the unread letter")
let exported = try JSONEncoder().encode(b.phoneValues(shareWeek: true, on: later))
check(!String(decoding: exported, as: UTF8.self).contains(secret), "shared phone snapshot omits the note")
check(b.deferTomorrowNote(id, at: later, calendar: cal) && b.state.tomorrowNote?.dueDay == 20270321, "one-day deferral uses the actual response day")
b = try Buddy(c, directory: dir)
b.updateTomorrowNote(focusing: true, at: later, calendar: cal)
check(b.state.tomorrowNote?.delivered == false && b.tomorrowNoteMouthRect == nil, "restart does not bypass the deferred date or intercept clicks on the pet")
b.updateTomorrowNote(focusing: false, at: day(3, 21), calendar: cal)
b.updateTomorrowNote(focusing: true, at: day(3, 21), calendar: cal)
check(b.state.tomorrowNote?.delivered == true && b.state.tomorrowNote?.receiptClosed != true && !b.deferTomorrowNote(id, calendar: cal), "delayed delivery cannot be deferred twice")
let second = b.state.tomorrowNote!
check(b.acceptTomorrowNote(id) && !b.acceptTomorrowNote(id), "accept consumes the note exactly once")
b = try Buddy(c, directory: dir)
check(b.state.tomorrowNote == nil && b.state.notes?.last?.text == c.tomorrowNote.journalEntry, "acceptance is durable and journal text is generic")
let stored = try Data(contentsOf: b.stateURL)
check(!String(decoding: stored, as: UTF8.self).contains(secret), "accepted note body is no longer stored in state")
check(TomorrowNote.nextDay(after: day(11, 6, hour: 23), calendar: cal) == 20271107, "fall DST uses tomorrow's calendar date")
check(TomorrowNote.nextDay(after: day(12, 31), calendar: cal) == 20280101, "year boundary")
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
func buttons(_ view: NSView) -> [NSButton] { [view as? NSButton].compactMap { $0 } + view.subviews.flatMap(buttons) }
var accepted = 0, postponed = 0, dismissed = 0
func card(for note: TomorrowNote) -> TomorrowNoteCard {
  TomorrowNoteCard(note: note, config: c, width: c.appearance.taskWidth,
                   accept: { accepted += 1 }, postpone: { postponed += 1 }, dismiss: { dismissed += 1 })
}
let card1 = card(for: first)
let win = NSWindow(contentRect: CGRect(origin: .zero, size: card1.fittingSize),
                   styleMask: [.borderless], backing: .buffered, defer: true)
win.contentView = card1
card1.layoutSubtreeIfNeeded()
let all = buttons(card1)
let paper = all.first { $0.title.contains(c.tomorrowNote.acceptLabel) }!
let nest = all.first { $0.title.contains(c.tomorrowNote.deferLabel) }!
all.first { $0 !== paper && $0 !== nest }!.performClick(nil)
check(dismissed == 1 && accepted == 0 && postponed == 0, "close is independent from acceptance or deferral")
func event(_ type: NSEvent.EventType, _ target: NSView) -> NSEvent {
  let point = target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)
  return NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                            timestamp: 0, windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
}
paper.mouseDown(with: event(.leftMouseDown, paper))
paper.mouseUp(with: event(.leftMouseUp, paper))
check(accepted == 1 && postponed == 0, "clicking the letter accepts")
paper.mouseDown(with: event(.leftMouseDown, paper))
paper.mouseDragged(with: event(.leftMouseDragged, nest))
paper.mouseUp(with: event(.leftMouseUp, nest))
check(accepted == 1 && postponed == 1, "dragging the letter into its nest postpones instead of accepting")
nest.performClick(nil)
check(postponed == 2, "nest button offers the same action with a single click")
check(!buttons(card(for: second)).contains { $0.title.contains(c.tomorrowNote.deferLabel) }, "second delivery offers no deferral control")
