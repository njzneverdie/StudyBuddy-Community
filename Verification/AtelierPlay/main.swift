import AppKit
import SwiftUI

var checks = 0
func check(_ ok: Bool, _ description: String) {
  precondition(ok, description)
  checks += 1
}
let file = URL(fileURLWithPath: CommandLine.arguments[1])
let fixtures = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
let art = URL(fileURLWithPath: CommandLine.arguments[3], isDirectory: true)
var c = try JSONDecoder().decode(Config.self, from: Data(contentsOf: file))
c.dailyLife.meals = []
let hour = Calendar.current.component(.hour, from: Date())
c.sleepStart = (hour + 2) % 24
c.sleepEnd = (hour + 3) % 24

func pet(_ fixture: String) throws -> Buddy {
  let buddy = try Buddy(c, directory: fixtures.appendingPathComponent(fixture))
  buddy.offline = false
  return buddy
}
let buddy = try pet("manual")
let clock = buddy.taskCompanion
let zero = buddy.uptime
clock.beginPainting(title: c.atelier.freeSessionTitle, now: zero, activity: .neutral)
let live = clock.session!
check(live.painting != nil && live.openEnded == true && buddy.action == "oilPainting", "manual painting starts at the easel")
check(buddy.phoneScene(at: Date()).frames.first?.hobby == .painting, "live canvas exports a painting scene")
clock.update(now: zero + 3_600, activity: .distraction)
check(clock.start == nil && clock.earned(at: zero + 7_200) == 3_600 && buddy.action != "oilPainting",
      "open-ended session continues for an hour and stops its brush during distraction")
clock.update(now: zero + 7_200, activity: .study)
check(clock.session?.painting == live.painting && clock.earned(at: zero + 7_215) == 3_615, "same canvas resumes after distraction")
clock.finish(.user, now: zero + 7_215)
check(clock.session == nil && buddy.latestGift?.id == live.painting?.id && buddy.latestGift?.finishedAt != nil, "ending a manual session gifts its original canvas")
buddy.deliverPainting(for: live)
clock.finish(.user, now: zero + 8_000)
check(buddy.state.paintingAlbum?.count == 1, "duplicate delivery and finish cannot make a second gift")
let gift = buddy.latestGift!
buddy.takePainting(UUID())
check(buddy.latestGift == gift, "stale acceptance does not consume another gift")
buddy.takePainting(gift.id)
let reopened = try pet("manual")
check(reopened.latestGift == nil && reopened.state.paintingAlbum == [gift], "accepted original stays in the album after reopening")

let timer = reopened.taskCompanion
timer.begin(id: "timed", title: "Timer", minutes: 1, now: zero, activity: .study)
let timed = timer.session!.painting!
check(timed.kind != gift.kind && timer.session?.goalSeconds == 60, "next timed painting starts with a new motif")
timer.update(now: zero + 59, activity: .study)
check(reopened.latestGift == nil && timer.session != nil, "no early timed gift")
timer.update(now: zero + 60, activity: .study)
check(timer.session == nil && reopened.latestGift?.id == timed.id && reopened.state.paintingAlbum?.count == 2, "reaching target delivers exactly once")
let persistedGift = try pet("manual")
check(persistedGift.latestGift?.id == timed.id, "unaccepted gift survives restart")

// Reproduce a 2.18 config on disk, including a personalized value in the same section.
let oldConfigURL = fixtures.appendingPathComponent("config-2.18.json")
var oldConfig = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
var oldAtelier = oldConfig["atelier"] as! [String: Any]
oldAtelier.removeValue(forKey: "pawStudio")
oldAtelier["freeSessionTitle"] = "My quiet painting hour"
oldConfig["atelier"] = oldAtelier
try JSONSerialization.data(withJSONObject: oldConfig).write(to: oldConfigURL)
let migrated = try Disk.loadConfig(at: oldConfigURL, defaults: file)
let studio = migrated.atelier.pawStudio
check(migrated.atelier.freeSessionTitle == "My quiet painting hour" && studio.colors.count == 3,
      "pre-stamp config receives its palette without replacing the customized atelier")
check(Set(studio.colors.map(\.id)).count == 3 && Set(studio.colors.map(\.hex)).count == 3,
      "all three pigment choices have distinct identities and colors")
let faint = studio.opacity(forHold: 0)
let medium = studio.opacity(forHold: studio.soakSeconds / 2)
let full = studio.opacity(forHold: studio.soakSeconds)
check(faint == studio.faintOpacity && faint < medium && medium < full
      && full == studio.opacity(forHold: studio.soakSeconds * 3),
      "a longer hold darkens the ink only until the paw is saturated")

var archived = try JSONSerialization.jsonObject(with: JSONEncoder().encode(gift)) as! [String: Any]
archived.removeValue(forKey: "pawPrint")
let vintage = try JSONDecoder().decode(SessionPainting.self, from: JSONSerialization.data(withJSONObject: archived))
check(vintage == gift && vintage.pawPrint == nil, "a pre-stamp artwork keeps its original identity and has no ink")

let firstSpot = CGPoint(x: 0.18, y: 0.24)
let secondSpot = CGPoint(x: 0.82, y: 0.77)
let otherArtwork = persistedGift.latestGift!
check(persistedGift.stampPainting(gift.id, at: firstSpot, pigment: studio.colors[0], opacity: medium),
      "an existing completed artwork accepts its first stamp")
let firstSigned = persistedGift.state.paintingAlbum!.first!
check(firstSigned.pawPrint?.hex == studio.colors[0].hex && firstSigned.pawPrint?.opacity == medium,
      "the stamp remembers the chosen ink and pressure")
check(persistedGift.stampPainting(gift.id, at: secondSpot, pigment: studio.colors[1], opacity: full),
      "restamping accepts a different location and ink")
let secondSigned = persistedGift.state.paintingAlbum!.first!
check(secondSigned.pawPrint?.x == secondSpot.x && secondSigned.pawPrint?.y == secondSpot.y
      && secondSigned.pawPrint?.hex == studio.colors[1].hex && secondSigned.pawPrint?.opacity == full,
      "replacement records the new point, pigment and darkness")
check(!persistedGift.stampPainting(gift.id, at: CGPoint(x: CGFloat.nan, y: 0), pigment: studio.colors[0], opacity: full)
      && !persistedGift.stampPainting(gift.id, at: firstSpot, pigment: studio.colors[0], opacity: .infinity)
      && !persistedGift.stampPainting(UUID(), at: firstSpot, pigment: studio.colors[0], opacity: full),
      "invalid input and a stale artwork selection cannot overwrite the signature")
let unknownInk = PawStudioSettings.Pigment(id: studio.colors[0].id, name: studio.colors[0].name, hex: "010203")
check(!persistedGift.stampPainting(gift.id, at: firstSpot, pigment: unknownInk, opacity: full)
      && !persistedGift.stampPainting(gift.id, at: CGPoint(x: 1.1, y: 0.5), pigment: studio.colors[0], opacity: full),
      "unconfigured ink and clicks outside the canvas are ignored")
let reopenedStudio = try pet("manual")
check(reopenedStudio.state.paintingAlbum == [secondSigned, otherArtwork]
      && reopenedStudio.latestGift?.id == timed.id && reopenedStudio.latestGift?.pawPrint == nil,
      "relaunch preserves the replacement and leaves the other artwork and its delivery intact")
check(reopenedStudio.stampPainting(gift.id, at: CGPoint(x: 0, y: 1), pigment: studio.colors[2], opacity: full),
      "a corner click still produces a visible mark")
let edgeSigned = reopenedStudio.state.paintingAlbum!.first!

let stateFile = fixtures.appendingPathComponent("manual/state.json")
let backup = fixtures.appendingPathComponent("manual/state-backup.json")
try FileManager.default.moveItem(at: stateFile, to: backup)
try FileManager.default.createDirectory(at: stateFile, withIntermediateDirectories: false)
check(!reopenedStudio.stampPainting(gift.id, at: firstSpot, pigment: studio.colors[0], opacity: full)
      && reopenedStudio.state.paintingAlbum?.first == edgeSigned,
      "a failed disk write reports failure and restores the last saved stamp")
try FileManager.default.removeItem(at: stateFile)
try FileManager.default.moveItem(at: backup, to: stateFile)
check(reopenedStudio.stampPainting(gift.id, at: firstSpot, pigment: studio.colors[0], opacity: full),
      "the same request succeeds after storage recovers")

var strokes = PawWipeStrokes()
let travel: CGFloat = 0.25
for x in [0.0, 0.01, 0.0, 0.02] { strokes.sample(x: x, travel: travel) }
check(strokes.passes == 0, "pointer jitter does not clean the paw")
for x in [0.35, 0.8, 0.83, 0.8] { strokes.sample(x: x, travel: travel) }
check(strokes.passes == 1, "continuing in the same direction earns just one wipe")
strokes.sample(x: 0.4, travel: travel)
check(strokes.passes == 2, "a genuine return stroke cleans a second time")
strokes.leaveSurface()
strokes.sample(x: 0.95, travel: travel)
check(strokes.passes == 2, "re-entry on the other side does not count as wiping through the air")
strokes.sample(x: 0.5, travel: travel)
strokes.sample(x: 0.85, travel: travel)
check(strokes.passes == 3, "a new on-surface stroke continues the cleaning interaction")

let service = RemindersService(try pet("tasks"))
service.addLocal("Task to complete", start: nil)
let item = service.localItems(in: .open)[0]
let taskClock = service.b.taskCompanion
taskClock.begin(id: item.key, title: item.title, minutes: 5, now: service.b.uptime - 10, activity: .study)
let checkedID = taskClock.session!.painting!.id
service.toggleLocal(item)
check(taskClock.session == nil && service.b.latestGift?.id == checkedID && service.localItems(in: .open).isEmpty, "checking the real local task delivers its canvas")
service.addLocal("Task to remove", start: nil)
let removed = service.localItems(in: .open)[0]
taskClock.begin(id: removed.key, title: removed.title, minutes: 10, now: service.b.uptime - 20, activity: .study)
service.deleteLocal(removed)
check(taskClock.session == nil && service.b.state.paintingAlbum?.count == 1 && service.b.latestGift?.id == checkedID, "deleting the real local task never delivers its unfinished painting")

let interrupted = try pet("suspend")
let current = interrupted.taskCompanion
current.beginPainting(title: c.atelier.freeSessionTitle, now: interrupted.uptime - 15, activity: .neutral)
let original = current.session!.painting!
check(!interrupted.stampPainting(original.id, at: firstSpot, pigment: studio.colors[0], opacity: full)
      && current.session?.painting == original, "a live canvas cannot be signed before it is delivered")
current.update(now: interrupted.uptime, activity: .distraction)
let frozen = current.session!.earned
interrupted.persist()
let restored = try pet("suspend")
let restoredClock = restored.taskCompanion
check(restoredClock.paused && restoredClock.start == nil && restoredClock.session?.painting == original
      && abs(restoredClock.earned(at: zero + 86_400) - frozen) < 0.001, "relaunch restores the exact canvas and never counts offline time")
restoredClock.setPaused(false, now: zero, activity: .study)
restoredClock.finish(.user, now: zero + 4)
check(restored.latestGift?.id == original.id && restored.state.paintingAlbum?.count == 1, "restored session delivers its original when finished")

let leisure = try pet("leisure")
leisure.activity = .neutral
leisure.taskCompanion.beginPainting(title:c.atelier.freeSessionTitle, now:leisure.uptime, activity:.neutral)
let loungeTime = c.weeklyLife.loungeStartMinute
let todayAtLounge = Calendar.current.date(bySettingHour:loungeTime / 60, minute:loungeTime % 60, second:0, of:Date())!
let weekendDate = (0..<8).compactMap { Calendar.current.date(byAdding:.day,value:$0,to:todayAtLounge) }
  .first(where: { c.weeklyLife.weekend(at:$0) != nil })!
leisure.loungeUntil = weekendDate.addingTimeInterval(c.weeklyLife.loungeSeconds)
leisure.loungeIsPreview = false
leisure.updateLounge(now:weekendDate, visible:true)
check(leisure.loungeUntil == nil && leisure.nextLounge == nil, "scheduled lounging gives the easel its space")
leisure.x = leisure.gardenTarget
leisure.nextVisit = .distantPast
leisure.garden(now:Date())
check(leisure.wateringSince == nil, "watering never overlaps an active oil painting")

let idle = try pet("cursor")
let s = c.cursorPlay, size = c.petSize
idle.x = c.width / 2
let x = idle.x, y = size * (1 + s.bandHeight / 2)
var elapsed = 10.0
@discardableResult func point(_ px: Double, _ seconds: Double, available: Bool = true, py: Double? = nil) -> Bool {
  elapsed += seconds
  return idle.playWithCursor(.init(x: px, y: py ?? y), now: elapsed, dt: 1 / c.fps, available: available)
}
check(point(x, 0) && idle.cursorPlay.phase == .watching, "hover starts watching")
check(point(x, s.dwellSeconds + 0.01) && idle.cursorPlay.phase == .chasing, "dwell starts chase")
for _ in 0..<5 { point(x, 0.1) }
check(idle.cursorPlay.phase == .chasing && idle.x == x, "a stationary pointer never earns a roll")
check(!point(x, s.roundSeconds) && idle.cursorPlay.phase == .waiting, "stationary round expires and hides light")
check(!point(x, s.cooldownSeconds / 2), "cooldown blocks immediate repeat")
point(x, s.cooldownSeconds / 2 + 0.1)
point(x, s.dwellSeconds + 0.01)
for index in 0..<s.pounces {
  let sign = index.isMultiple(of: 2) ? 1.0 : -1.0
  point(x + sign * (size * s.stride + 1), 0.1)
}
check(idle.cursorPlay.phase == .rolling, "alternating sweeps trigger a roll")
check(!point(x, s.rollSeconds + 0.01) && idle.cursorPlay.phase == .waiting, "roll ends and hides light")
point(idle.x, s.cooldownSeconds + 0.01)
point(idle.x, s.dwellSeconds + 0.01)
check(!point(idle.x, 0.1, available: false) && idle.cursorPlay.phase == .waiting, "unavailable panel hides an active game")
idle.activity = .study
check(!point(idle.x, s.cooldownSeconds + 0.01), "focus prevents new cursor play")
idle.activity = .neutral
idle.taskCompanion.beginPainting(title: c.atelier.freeSessionTitle, now: idle.uptime, activity: .neutral)
check(!point(idle.x, s.dwellSeconds), "manual painting has priority over cursor")
idle.taskCompanion.discard(id: idle.taskCompanion.session!.taskID)
check(!point(idle.x, s.dwellSeconds, py: 0), "clicking the dog does not start the light game")

// Compare decoded pixels so PNG metadata and unrelated file differences cannot satisfy the test.
@MainActor func render(_ work: SessionPainting, progress: Double) throws -> (png: Data, bytes: [UInt8]) {
  let width = 240, height = 192
  let png = try OilCanvas(work: work, progress: progress).png(width: 600)
  guard let rep = NSBitmapImageRep(data: png), let decoded = rep.cgImage,
        decoded.width == 600 && decoded.height == 480,
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw CocoaError(.coderInvalidValue) }
  ctx.draw(decoded, in: .init(x: 0, y: 0, width: width, height: height))
  let bytes = Array(UnsafeBufferPointer(start: ctx.data!.assumingMemoryBound(to: UInt8.self), count: height * width * 4))
  return (png, bytes)
}
func differences(_ a: [UInt8], _ b: [UInt8]) -> Int {
  stride(from: 0, to: a.count, by: 4).filter { i in
    (0..<3).contains { abs(Int(a[i+$0]) - Int(b[i+$0])) > 12 }
  }.count
}
try MainActor.assumeIsolated {
  _ = NSApplication.shared
  let base = try render(gift, progress: 1).bytes
  for (signed, target) in [(firstSigned, firstSpot), (secondSigned, secondSpot), (edgeSigned, CGPoint(x: 0, y: 1))] {
    let result = try render(signed, progress: 1)
    var inside = 0, outside = 0
    // In the decoded image row zero is the top, matching the album's canvas gesture.
    for y in 0..<192 {
      for x in 0..<240 {
        let offset = (y * 240 + x) * 4
        guard (0..<3).contains(where: { abs(Int(base[offset + $0]) - Int(result.bytes[offset + $0])) > 12 }) else { continue }
        if abs(Double(x) / 240 - target.x) < 0.16 && abs(Double(y) / 192 - target.y) < 0.18 {
          inside += 1
        } else {
          outside += 1
        }
      }
    }
    check(inside > 8 && outside == 0, "the exported signature appears at the clicked location only, including a corner")
    if signed == secondSigned {
      try result.png.write(to: art.appendingPathComponent("paw-signed.png"), options: .atomic)
    }
  }
  var photos: [[UInt8]] = []
  for motif in c.atelier.motifs {
    let work = SessionPainting(id: UUID(), kind: motif.kind, title: motif.title, symbol: motif.symbol, pigmentSeed: 415, finishedAt: nil)
    let result = try render(work, progress: 1)
    try result.png.write(to: art.appendingPathComponent(motif.kind.rawValue + ".png"), options: .atomic)
    let first = try render(work, progress: 0.1)
    check(differences(first.bytes, result.bytes) > 500, "painting progresses beyond underpainting")
    let repeatBytes = try render(work, progress: 1).bytes
    let meaningful = differences(repeatBytes, result.bytes)
    let maxDelta = zip(repeatBytes, result.bytes).map { abs(Int($0) - Int($1)) }.max() ?? 0
    print("Repeat " + motif.kind.rawValue + ": " + String(meaningful) + " changed pixels, maximum delta " + String(maxDelta))
    check(meaningful == 0, "the same seed reproduces the same visible marks")
    photos.append(result.bytes)
  }
  check(photos.count == 3, "three rendered motifs")
  for i in photos.indices {
    for j in photos.indices where j > i {
      check(differences(photos[i], photos[j]) > 4_000, "motifs are visibly different")
    }
  }
}
print("PASS \(checks) atelier and cursor checks")
print("PNG: " + art.path)
