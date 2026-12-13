import Darwin
import Foundation

private struct Failure: Error { let message: String }

@main @MainActor
struct Checks {
  static func require(_ condition: Bool, _ message: String) throws {
    if !condition { throw Failure(message: message) }
  }
  static func files(_ dir: URL) throws -> [URL] {
    try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).filter { $0.pathExtension == "room" }
  }
  static func main() async throws {
    let arguments = CommandLine.arguments
    let storage = URL(fileURLWithPath: arguments[1], isDirectory: true)
    let secret = String(repeating: "a", count: 64)
    let fast = Duration.milliseconds(40)
    if arguments.contains("--holder") {
      let active = ClassroomCloseJournal(directory: storage, retryDelay: fast) { _ in false }
      try active.track(secret)
      print("ready")
      fflush(stdout)
      try await Task.sleep(for: .seconds(120))
      withExtendedLifetime(active) {}
      return
    }

    let owner = Process(), signal = Pipe()
    owner.executableURL = URL(fileURLWithPath: arguments[0])
    owner.arguments = [storage.path, "--holder"]
    owner.standardOutput = signal
    try owner.run()
    defer { if owner.isRunning { owner.terminate() } }
    try require(String(decoding: signal.fileHandleForReading.availableData, as: UTF8.self).contains("ready"), "room holder failed")
    let records = try files(storage)
    try require(records.count == 1, "missing protected record")
    let perms = try FileManager.default.attributesOfItem(atPath: records[0].path)[.posixPermissions] as? Int
    let dirPerms = try FileManager.default.attributesOfItem(atPath: storage.path)[.posixPermissions] as? Int
    try require(perms == 0o600 && dirPerms == 0o700, "insecure journal permissions")

    var attempted = 0
    var offline: ClassroomCloseJournal? = ClassroomCloseJournal(directory: storage, retryDelay: fast) { _ in
      attempted += 1
      return false
    }
    offline?.recover()
    try require(offline?.hasPending == false && attempted == 0, "another live app's room was closed")
    kill(owner.processIdentifier, SIGKILL)
    owner.waitUntilExit()
    offline?.recover()
    try require(offline?.hasPending == true, "crashed process's room was missed")
    let clock = ContinuousClock(), began = clock.now
    await offline?.waitForClosures(upTo: .milliseconds(200))
    try require(attempted > 1 && began.duration(to: clock.now) < .seconds(2), "offline shutdown did not retry or was not bounded")
    try require(try files(storage).count == 1, "offline journal lost before acknowledgement")
    offline = nil

    var recovered: [String] = []
    let next = ClassroomCloseJournal(directory: storage, retryDelay: fast) { recovered.append($0); return true }
    for _ in 0..<30 where recovered.isEmpty {
      next.recover()
      await next.waitForClosures(upTo: .milliseconds(100))
      if recovered.isEmpty { try await Task.sleep(for: fast) }
    }
    try require(recovered == [secret] && (try files(storage)).isEmpty, "next launch failed to close abandoned room exactly once")

    let live = String(repeating: "b", count: 64)
    try next.track(live)
    try next.track(live)
    next.recover()
    try require(!next.hasPending && (try files(storage)).count == 1, "captured a live lease in the same process")
    next.closeActive()
    next.closeActive()
    await next.waitForClosures(upTo: .seconds(2))
    try require(recovered == [secret, live] && (try files(storage)).isEmpty, "normal close did not remove a confirmed room")

    let memory = ClassroomCloseJournal(directory: nil, retryDelay: fast) { _ in true }
    try memory.track(live)
    try require((try files(storage)).isEmpty, "in-memory fixture wrote a real file")
    memory.closeActive()
    await memory.waitForClosures(upTo: .seconds(1))

    let durable = String(repeating: "d", count: 64)
    var first: ClassroomCloseJournal? = ClassroomCloseJournal(directory: storage, retryDelay: fast) { _ in false }
    try first?.prepareToClose(durable)
    try first?.prepareToClose(durable)
    let marker = try FileManager.default.contentsOfDirectory(at: storage, includingPropertiesForKeys: nil)
    try require(marker.count == 1 && marker[0].pathExtension == "intent", "persistent host used legacy abandoned-room format")
    next.recover()
    try require(!next.hasPending, "another process claimed a locked close intent")
    first = nil

    // A surviving snapshot means the attempted close never committed, even if there is
    // also a stale unlocked legacy record for the same room.
    let legacy = storage.appendingPathComponent(UUID().uuidString + ".room")
    try Data(durable.utf8).write(to: legacy)
    next.recover(preserving: durable)
    try require(!next.hasPending && (try FileManager.default.contentsOfDirectory(atPath: storage.path)).isEmpty,
                "recovery revoked the restored room")

    // A close immediately after launch never passed through publish/track.
    try next.prepareToClose(durable)
    next.finishClose(durable)
    next.finishClose(durable)
    await next.waitForClosures(upTo: .seconds(2))
    try require(recovered == [secret, live, durable], "explicit close before publication was lost or duplicated")

    first = ClassroomCloseJournal(directory: storage, retryDelay: fast) { _ in false }
    try first?.prepareToClose(durable)
    first = nil // Simulate death after deleting the snapshot but before issuing the request.
    next.recover(preserving: live)
    await next.waitForClosures(upTo: .seconds(2))
    try require(recovered == [secret, live, durable, durable] &&
                (try FileManager.default.contentsOfDirectory(atPath: storage.path)).isEmpty,
                "recovery dropped a committed close when a different room was saved")
    print("PASS journal permissions, live locks, SIGKILL recovery, bounded offline retry, explicit and duplicate close, durable-room crash windows, relaunch before publication, legacy migration and memory-only storage.")
  }
}
