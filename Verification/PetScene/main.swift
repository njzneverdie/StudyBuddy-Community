import AppKit
import Foundation

func check(_ condition: Bool, _ label: String) {
  precondition(condition, label)
  print("PASS " + label)
}
let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: base) }
let defaults = try JSONDecoder().decode(Config.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
let pet = try Buddy(defaults, directory: base)
let original = CompanionSnapshot(format: CompanionSnapshot.identifier, updatedAt: Date(), values: pet.snapshotValues)
let legacy = try JSONDecoder().decode(CompanionSnapshot.self, from: JSONEncoder().encode(original)).checked()
check(legacy.values.scene == nil && legacy.values.lastBake == nil, "older v1 snapshots decode without inventing a scene or a bake")
let usbRoot = base.appendingPathComponent("USB")
let usb = USBSceneShare(folder: usbRoot, device: "fixture-device")
let key = "StudyBuddy.SceneTests." + UUID().uuidString
let preferences = UserDefaults(suiteName: key)!
defer { preferences.removePersistentDomain(forName: key) }
let link = PhoneLink(defaults: preferences, usb: usb)
let share = base.appendingPathComponent("StudyBuddy.json")
func until(_ condition: () -> Bool) -> Bool {
  let deadline = Date().addingTimeInterval(5)
  while !condition() && Date() < deadline {
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
  }
  return condition()
}
func read(_ file: URL) -> CompanionSnapshot? {
  guard let data = try? Data(contentsOf: file) else { return nil }
  return try? JSONDecoder().decode(CompanionSnapshot.self, from: data).checked()
}
let sensitive = "PRIVATE_FIXTURE_MUST_NEVER_BE_IN_A_SCENE"
pet.bubble = sensitive
pet.heartUntil = Date().addingTimeInterval(2)
pet.visitorStudying = true
pet.previewWash([.shower, .washFace])
link.connect(share, buddy: pet)
check(until { read(share)?.values.scene?.frames.first?.action == .shower }, "production file writer emits a shower without waiting for a pet save")
let exported = try Data(contentsOf: share)
let snapshot = try JSONDecoder().decode(CompanionSnapshot.self, from: exported).checked()
let scene = snapshot.values.scene!
let shower = scene.frames[0]
func modifiedSnapshot(_ edit: (inout [String: Any]) -> Void) throws -> CompanionSnapshot {
  var object = try JSONSerialization.jsonObject(with: exported) as! [String: Any]
  var values = object["values"] as! [String: Any]
  edit(&values)
  object["values"] = values
  return try JSONDecoder().decode(CompanionSnapshot.self, from: JSONSerialization.data(withJSONObject: object)).checked()
}
let badHistory = try modifiedSnapshot { $0["lastBake"] = ["title": ["corrupt"], "frame": NSNull()] }
let repaired = try JSONSerialization.jsonObject(with: JSONEncoder().encode(badHistory)) as! [String: Any]
check(badHistory == snapshot && (repaired["values"] as? [String: Any])?["lastBake"] == nil,
      "a structurally corrupt archive is stripped on re-export and the live shower survives")
let showerData = try JSONSerialization.jsonObject(with: JSONEncoder().encode(shower))
let wrongHistory = try modifiedSnapshot { $0["lastBake"] = ["title": "cookie", "frame": showerData] }
check(wrongHistory == snapshot, "a decoded but invalid archive cannot hide a live scene")
check((try? modifiedSnapshot { $0["lastBake"] = "broken"; $0["scene"] = "broken" }) == nil,
      "lossy history decoding never suppresses a malformed live scene")
check((try? modifiedSnapshot { $0["lastBake"] = "broken"; $0["food"] = 150 }) == nil,
      "an invalid required live value still rejects the snapshot")
check((try? modifiedSnapshot { $0["lastBake"] = "broken"; $0["week"] = ["minutes":"private"] }) == nil,
      "the optional archive exception does not extend to weekly summaries")
check(scene.frames.map(\.action) == [.shower, .washFace] && shower.sprite == "idle",
      "wash props select shower and face wash even when the base artwork is idle")
check(scene.frame(at: shower.endsAt)?.action == .washFace && scene.frame(at: scene.frames.last!.endsAt) == nil,
      "wash progression and expiration are unambiguous at exact boundaries")
check(shower.visitorStudying == true && shower.heartUntil != nil && shower.outfit == nil
      && !String(decoding: exported, as: UTF8.self).contains(sensitive), "overlays are captured without private speech or task data")
check(!FileManager.default.fileExists(atPath: usb.file.path), "no USB data appears before authorization")
if CommandLine.arguments.count > 2 {
  try exported.write(to: URL(fileURLWithPath: CommandLine.arguments[2]), options: .atomic)
}
link.setUSB(true, buddy: pet)
check(until { read(usb.file)?.values.scene?.frames.first?.action == .shower }, "explicit single-device consent exports the live scene")
check(try FileManager.default.attributesOfItem(atPath: usb.file.path)[.posixPermissions] as? Int == 0o600,
      "USB snapshot is private from creation")
check(!USBSceneShare(folder: usbRoot, device: "different-device").enabled, "another receiver cannot use the scene consent")
let quotaDate = Date()
let quota = CompanionUsage(chatGPT: [.init(title: "每週", usedPercent: 25, resetsAt: quotaDate.addingTimeInterval(7000))],
                           claude: [.init(title: "5 小時", usedPercent: 0, resetsAt: nil)],
                           chatGPTCheckedAt: quotaDate, claudeCheckedAt: quotaDate)
link.usageDidChange(quota, buddy: pet)
check(!link.syncsUsage && read(share)?.usage == nil && read(usb.file)?.usage == nil,
      "existing pet-sharing choices do not silently add accounts")
link.setUsage(true, buddy: pet)
check(until { read(usb.file)?.usage == quota } && read(share)?.usage == nil,
      "paired phone receives account readings without writing them to an arbitrary export")
link.setUsageFile(true, buddy: pet)
check(until { read(share)?.usage == quota }, "selected private file can receive the same readings")
link.setUsage(false, buddy: pet)
check(until { read(usb.file)?.usage == nil } && read(share)?.usage == quota,
      "paired export withdraws usage without stopping pet updates or file sharing")
link.setUsageFile(false, buddy: pet)
check(until { read(share)?.usage == nil && read(share)?.values.scene != nil },
      "disabling file quota sharing removes readings while leaving the pet")
let corruptQuota = try modifiedSnapshot { $0["usage"] = ["chatGPT": "oops"] }
check(corruptQuota == snapshot, "a malformed optional quota field does not interrupt legacy pet scenes")
do {
  let directory = base.appendingPathComponent("new-phone")
  let first = USBSceneShare(folder: directory, device: "first")
  try first.setEnabled(true)
  var personal = snapshot
  personal.values.usage = quota
  first.write(personal, force: true)
  check(until { read(first.file)?.usage == quota }, "first phone has a private quota snapshot")
  let other = USBSceneShare(folder: directory, device: "second")
  try other.setEnabled(true)
  check(read(other.file) == nil, "binding a different phone retires the previous quota before authorizing delivery")
}
link.setUSB(false, buddy: pet)
let revoked = try JSONSerialization.jsonObject(with: Data(contentsOf: usb.file)) as! [String: Any]
check(revoked["format"] as? String == "StudyBuddy.snapshot.unlinked.v1" && revoked["values"] == nil,
      "revocation replaces the USB export with an empty unlink record")
pet.wash = nil
pet.preview(0)
let workout = pet.phoneScene(at: Date()).frames[0]
check(workout.action == .workout && workout.exercise == defaults.dailyLife.exercises[0].move.rawValue
      && workout.repetition(at: workout.startsAt) == 1 && workout.repetition(at: workout.endsAt) == nil,
      "Mac workout exports the exact configured exercise, reps, and end")
var hostile = workout
hostile.totalReps = Int.max
hostile.repSeconds = Double.leastNonzeroMagnitude
hostile.setStartedAt = workout.startsAt.addingTimeInterval(-100)
check(hostile.repetition(at: workout.startsAt) == Int.max, "huge crafted rep counters cannot overflow")
pet.previewIndex = nil
pet.state.sick = true
check(pet.phoneScene(at: Date()).frames[0].action == .sick, "health scene has the same precedence as the desktop")
pet.state.sick = false
pet.activity = .study
let focus = pet.phoneScene(at: Date()).frames[0]
check(focus.action == .study && focus.activity == "study" && focus.studyMinutes != nil,
      "study has an activity classification and minutes without a task title")
link.showsScene = { false }
link.write(pet)
check(until { read(share) != nil && read(share)?.values.scene == nil }, "hiding the desktop pet clears its shared scene")
let ordered = read(share)!
let earlier = ordered.updatedAt.addingTimeInterval(-60)
check(ordered.revision! >= Int64(ordered.updatedAt.timeIntervalSince1970 * 1_000),
      "new Mac publication order starts at the real epoch millisecond floor")
preferences.removeObject(forKey: "StudyBuddy.phoneSnapshotRevision")
let afterRestart = PhoneLink(defaults: preferences, usb: USBSceneShare(folder: base, device: nil))
afterRestart.showsScene = { false }
afterRestart.currentTime = { earlier }
afterRestart.write(pet, force: true)
check(until { read(share)?.updatedAt == earlier && read(share)?.isNewer(than: ordered) == true },
      "Mac restart after clearing the counter and rolling back the clock recovers file order and the true observation time")
let afterRollback = read(share)!
afterRestart.disconnect()
check(until {
  guard let bytes = try? Data(contentsOf: share),
        let removed = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any] else { return false }
  return removed["format"] as? String == "StudyBuddy.snapshot.unlinked.v1"
    && (removed["revision"] as? Int64 ?? 0) > afterRollback.revision!
}, "unlink also advances producer order after a clock rollback")
let oldUSBRevocation = revoked["revision"] as! Int64
preferences.removeObject(forKey: "StudyBuddy.phoneSnapshotRevision")
let restoredUSB = USBSceneShare(folder: usbRoot, device: "fixture-device")
check(restoredUSB.storedRevision() == oldUSBRevocation && USBSceneShare(folder: usbRoot, device: "not-this-phone").storedRevision() == nil,
      "only the authorized USB device can recover its previous revocation watermark")
let usbOnly = PhoneLink(defaults: preferences, usb: restoredUSB)
usbOnly.currentTime = { earlier.addingTimeInterval(-120) }
usbOnly.setUSB(true, buddy: pet)
check(until { (read(restoredUSB.file)?.revision ?? 0) > oldUSBRevocation },
      "new Mac publisher with erased counter and backwards clock can explicitly reconnect after a USB revocation")
usbOnly.setUSB(false, buddy: pet)
// Full preference loss leaves the chosen iCloud document as the sole ordering evidence.
let fileOnlySuite = "StudyBuddy.WipedPublisher." + UUID().uuidString
let clean = UserDefaults(suiteName: fileOnlySuite)!
defer { clean.removePersistentDomain(forName: fileOnlySuite) }
let sharedDocument = base.appendingPathComponent("file-only.json")
let freshPublisher = { (time: Date, queue: OperationQueue) -> PhoneLink in
  clean.removePersistentDomain(forName: fileOnlySuite)
  let publisher = PhoneLink(defaults: clean, queue: queue, usb: USBSceneShare(folder: base, device: nil))
  publisher.currentTime = { time }
  return publisher
}
let t0 = Date(), firstPublisher = freshPublisher(t0, OperationQueue())
firstPublisher.connect(sharedDocument, buddy: pet)
check(until { firstPublisher.lastWritten != nil }, "initial file-only export succeeded")
let firstRecord = try Data(contentsOf: sharedDocument), firstFileOnly = read(sharedDocument)!
let stalled = OperationQueue()
stalled.isSuspended = true
let wiped = freshPublisher(t0.addingTimeInterval(-3600), stalled)
wiped.connect(sharedDocument, buddy: pet)
wiped.write(pet)
let bytesWhileStalled = try Data(contentsOf: sharedDocument)
check(wiped.lastWritten == nil && bytesWhileStalled == firstRecord,
      "explicit selection returns while file coordination is suspended")
stalled.isSuspended = false
check(until { wiped.lastWritten != nil }, "wiped publisher writes to the reselected path")
let restoredRecord = try Data(contentsOf: sharedDocument), restored = read(sharedDocument)!
check(restored.isNewer(than: firstFileOnly), "full defaults wipe plus one-hour rollback recovers order from the chosen document")
wiped.disconnect()
check(until { read(sharedDocument) == nil }, "wiped file publisher can revoke its selected record")
let retiredRecord = try Data(contentsOf: sharedDocument)
let retired = try JSONSerialization.jsonObject(with: retiredRecord) as! [String: Any]
let reopened = freshPublisher(t0.addingTimeInterval(-7200), OperationQueue())
reopened.connect(sharedDocument, buddy: pet)
check(until { reopened.lastWritten != nil }, "explicit reselect of retired file after second full preference wipe succeeds")
let rebornRecord = try Data(contentsOf: sharedDocument)
check(read(sharedDocument)!.revision! > (retired["revision"] as! Int64), "restored publisher outranks the old file tombstone")
if CommandLine.arguments.count > 4 {
  try JSONEncoder().encode([firstRecord, restoredRecord, retiredRecord, rebornRecord])
    .write(to: URL(fileURLWithPath: CommandLine.arguments[4]))
}
let unknown = base.appendingPathComponent("other.json")
let nonSnapshot: [String: Any] = ["format":"AnotherDocument", "revision":Int64.max, "updatedAt":t0.timeIntervalSinceReferenceDate]
try JSONSerialization.data(withJSONObject: nonSnapshot).write(to: unknown)
let chosen = freshPublisher(t0, OperationQueue())
chosen.connect(unknown, buddy: pet)
check(until { chosen.lastWritten != nil } && read(unknown)?.revision == Int64(t0.timeIntervalSince1970 * 1_000),
      "explicitly replacing an unrelated JSON file cannot import its arbitrary revision")
// An older selected file and a newer USB removal belong to the same Mac ordering clock.
do {
  let suite = "StudyBuddy.MixedRecovery." + UUID().uuidString
  let prefs = UserDefaults(suiteName: suite)!
  defer { prefs.removePersistentDomain(forName: suite) }
  let file = base.appendingPathComponent("mixed-file.json")
  let folder = base.appendingPathComponent("mixed-usb")
  func transmitter() -> PhoneLink {
    PhoneLink(defaults: prefs, usb: USBSceneShare(folder: folder, device: "mixed-phone"))
  }
  let original = transmitter()
  original.currentTime = { t0 }
  original.setUSB(true, buddy: pet)
  original.connect(file, buddy: pet)
  check(until { original.lastWritten != nil && read(file) != nil && read(original.usb.file) == read(file) },
        "file and paired USB received the first mixed-source publication")
  let first = try Data(contentsOf: file)
  original.currentTime = { t0.addingTimeInterval(-60) }
  original.write(pet, force: true)
  check(until { read(file)?.updatedAt == t0.addingTimeInterval(-60) && read(original.usb.file) == read(file) },
        "both sources hold the same live revision before the USB revocation")
  let fileBeforeWipe = try Data(contentsOf: file)
  original.currentTime = { t0.addingTimeInterval(300) }
  original.setUSB(false, buddy: pet)
  let removal = try Data(contentsOf: original.usb.file)
  let header = try JSONSerialization.jsonObject(with: removal) as! [String: Any]
  let usbWatermark = header["revision"] as! Int64
  let selectedRevision = read(file)!.revision!
  check(header["format"] as? String == "StudyBuddy.snapshot.unlinked.v1" && selectedRevision < usbWatermark,
        "the still-selected file is older than the completed USB removal")

  prefs.removePersistentDomain(forName: suite)
  let restored = transmitter()
  let realTime = t0.addingTimeInterval(-3600)
  restored.currentTime = { realTime }
  restored.connect(file, buddy: pet)
  check(until { restored.lastWritten != nil && read(file)?.updatedAt == realTime },
        "after total preference loss the Mac explicitly reselects the older document")
  let resumedFile = try Data(contentsOf: file)
  let firstResumedRevision = read(file)!.revision!
  restored.setUSB(true, buddy: pet)
  check(until { read(restored.usb.file)?.updatedAt == realTime && read(restored.usb.file) == read(file) },
        "explicit USB reauthorization writes the fresh snapshot to both transports")
  let resumedUSB = try Data(contentsOf: restored.usb.file)
  let usbRevision = read(restored.usb.file)!.revision!
  check(firstResumedRevision > usbWatermark && usbRevision > firstResumedRevision,
        "first restored file and reauthorized USB must both outrank U (F=\(selectedRevision), U=\(usbWatermark), file=\(firstResumedRevision), USB=\(usbRevision))")
  if CommandLine.arguments.count > 5 {
    let output = URL(fileURLWithPath: CommandLine.arguments[5])
    for (name, last) in [("mixed-file", resumedFile), ("mixed-usb", resumedUSB)] {
      try JSONEncoder().encode([first, fileBeforeWipe, removal, last])
        .write(to: output.appendingPathComponent(name + ".json"), options: .atomic)
    }
  }
}
pet.approachingMeal = true
pet.heartUntil = .distantPast
pet.activity = .neutral
var walk: CompanionSnapshot.Scene?
var changes = 0
var emitted: [CompanionSnapshot] = []
for t in 0...400 {
  let time = earlier.addingTimeInterval(Double(t))
  let new = pet.phoneScene(at: time, previous: walk)
  if let old = walk, old != new {
    precondition(time < old.frames[0].endsAt, "Mac renews before expiry")
  }
  if walk != new {
    changes += 1
    var observed = pet.snapshotValues
    observed.scene = new
    emitted.append(.init(format: CompanionSnapshot.identifier, updatedAt: time, values: observed, revision: Int64(changes)))
  }
  precondition(new.frame(at: time)?.renewable == true && new.frame(at: time)?.action == .walk)
  walk = new
}
check(changes > 1 && changes < 12, "400 seconds of real Mac walking produce overlapping finite leases")
pet.approachingMeal = false
pet.taskCompanion.makePainting = { pet.newPainting() }
pet.taskCompanion.beginPainting(title: sensitive, now: 500, activity: .study)
let oil = pet.phoneScene(at: earlier.addingTimeInterval(401), previous: walk)
let work = oil.frames[0]
check(work.action == .hobby && work.hobby == .painting && work.renewable == true && work.hobbyStartedAt == nil,
      "focus oil painting uses an existing v1 hobby without a private task title or session start")
var painting = pet.snapshotValues
painting.scene = oil
let artwork = CompanionSnapshot(format: CompanionSnapshot.identifier, updatedAt: work.startsAt, values: painting, revision: Int64(changes + 1))
check(!String(decoding: try JSONEncoder().encode(artwork), as: UTF8.self).contains(sensitive), "private focus title omitted")
emitted.append(artwork)
if CommandLine.arguments.count > 3 {
  try JSONEncoder().encode(emitted).write(to: URL(fileURLWithPath: CommandLine.arguments[3]))
}
print("Scene regressions passed")
