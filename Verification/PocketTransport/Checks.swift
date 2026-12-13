import Foundation

@main struct Checks {
  @MainActor static func main() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    defer { UserDefaults.standard.removePersistentDomain(forName: PhoneRules.shared.group) }
    let file = root.appendingPathComponent("pet.json")
    let now = Date()
    func pet(_ seconds: Double, _ stage: Int) -> CompanionSnapshot {
      .init(format: CompanionSnapshot.identifier, updatedAt: now.addingTimeInterval(seconds),
            values: .init(stage: stage, sets: 1, harvest: 1, food: 42, mood: 47))
    }
    func save(_ snapshot: CompanionSnapshot) throws {
      try JSONEncoder().encode(snapshot).write(to: file, options: .atomic)
    }
    var passes = 0
    func check(_ value: Bool, _ message: String) {
      precondition(value, message); passes += 1
    }
    let first = pet(0, 2), second = pet(1, 3)
    try save(first)
    try await PhoneStore.selectFile(file)
    let picked = await PhoneStore.latestSnapshot()
    check(!PhoneStore.usesUSB && picked == first, "selected document is shared")
    try save(second)
    let updated = await PhoneStore.latestSnapshot()
    check(updated == second, "provider refreshes while no app UI is running")
    try save(first)
    let older = await PhoneStore.latestSnapshot()
    check(older == second, "older data cannot replace newer confirmed snapshot")
    try Data("{".utf8).write(to: file, options: .atomic)
    let fallback = await PhoneStore.latestSnapshot()
    check(fallback == second, "bad input retains last good snapshot")
    do { _ = try await PhoneStore.refreshScene(); preconditionFailure("Expected actionable file error") }
    catch { passes += 1 }
    let removal: [String: Any] = ["format": "StudyBuddy.snapshot.unlinked.v1", "updatedAt": second.updatedAt.timeIntervalSinceReferenceDate]
    try JSONSerialization.data(withJSONObject: removal).write(to: file, options: .atomic)
    let revoked = await PhoneStore.latestSnapshot()
    check(revoked == nil && PhoneStore.snapshot == nil, "Mac unlink clears cache at same timestamp")
    try save(first)
    let stale = await PhoneStore.latestSnapshot()
    check(stale == nil, "older deliveries cannot resurrect a revoked snapshot")
    try PhoneStore.selectUSB(false)
    try save(second)
    let disabled = await PhoneStore.latestSnapshot()
    check(disabled == nil && !PhoneStore.sceneLinked, "phone unlink stops reads despite local file changes")
    try PhoneStore.selectUSB(true)
    check(PhoneStore.sceneLinked && PhoneStore.usesUSB && PhoneStore.snapshot == nil, "explicit USB re-pair starts a fresh generation")
    if let path = CommandLine.arguments.dropFirst().first {
      let records = try JSONDecoder().decode([Data].self, from: Data(contentsOf: URL(fileURLWithPath: path)))
      precondition(records.count == 4)
      try records[0].write(to: file, options: .atomic)
      try await PhoneStore.selectFile(file)
      let initial = await PhoneStore.latestSnapshot()
      check(initial != nil, "phone selects the original Mac file exactly once")
      try records[1].write(to: file, options: .atomic)
      let restored = await PhoneStore.latestSnapshot()
      check(restored != nil && restored!.updatedAt < initial!.updatedAt && restored!.isNewer(than: initial!),
            "existing phone bookmark accepts Mac's first snapshot after full reset and clock rollback")
      try records[0].write(to: file, options: .atomic)
      let lateFirst = await PhoneStore.latestSnapshot()
      check(lateFirst == restored, "delayed pre-reset snapshot cannot overwrite the restored Mac")
      try records[2].write(to: file, options: .atomic)
      let removed = await PhoneStore.latestSnapshot()
      check(removed == nil, "Mac removal still clears the phone with the original bookmark")
      try records[1].write(to: file, options: .atomic)
      let late = await PhoneStore.latestSnapshot()
      check(late == nil, "a delayed live packet cannot undo that removal")
      try records[3].write(to: file, options: .atomic)
      let resumed = await PhoneStore.latestSnapshot()
      check(resumed != nil && resumed!.updatedAt < restored!.updatedAt && resumed!.isNewer(than: restored!),
            "Mac can restart sharing over the same phone bookmark after a revoked-file reset")
      try records[2].write(to: file, options: .atomic)
      let delayedRemoval = await PhoneStore.latestSnapshot()
      check(delayedRemoval == resumed, "an old unlink cannot erase the explicitly resumed share")
    }
    print("Pocket background transport: \(passes) checks passed.")
  }
}
