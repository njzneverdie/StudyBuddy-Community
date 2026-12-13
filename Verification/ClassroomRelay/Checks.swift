import Foundation
import Darwin

@main
struct ClassroomRelayChecks {
  struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
  }

  static func main() throws {
    let args = Array(CommandLine.arguments.dropFirst())
    if args.first == "owner" {
      try runOwner(directory: URL(fileURLWithPath: args[1]), resistance: args[2])
      return
    }
    try naturalExit()
    try explicitStop()
    try ownerDeath(resistance: "normal")
    try ownerDeath(resistance: "ignore-term")
    print("PASS: natural exit and status, output and literal arguments, normal stop, SIGKILL of owner, and forced relay cleanup.")
  }

  static func naturalExit() throws {
    let output = Pipe()
    let expected = "space $dollar; & \"quoted\""
    let relay = ClassroomRelayWatchdog(executable: "/bin/sh", arguments: ["-c",
      #"printf '%s' "$1"; printf ' stderr' >&2; exit 23"#, "fixture", expected], output: output, graceSeconds: 1)
    let ended = DispatchSemaphore(value: 0)
    relay.process.terminationHandler = { _ in ended.signal() }
    try relay.process.run()
    guard ended.wait(timeout: .now() + 5) == .success, relay.process.terminationStatus == 23,
          String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) == expected + " stderr"
    else { throw Failure("Natural relay exit, output, arguments, or termination callback failed") }
  }

  static func explicitStop() throws {
    let relay = ClassroomRelayWatchdog(executable: "/bin/sleep", arguments: ["60"], output: Pipe(), graceSeconds: 1)
    try relay.process.run()
    relay.stop()
    relay.stop()
    try waitUntil("explicit shutdown") { !relay.process.isRunning }
  }

  static func ownerDeath(resistance: String) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let owner = Process()
    owner.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    owner.arguments = ["owner", directory.path, resistance]
    try owner.run()
    var killed = false
    defer { if !killed && owner.isRunning { owner.terminate() } }
    let relayPID = try readPID("relay", in: directory)
    let watchdogPID = try readPID("watchdog", in: directory)
    let start = ContinuousClock.now
    guard kill(relayPID, 0) == 0, kill(watchdogPID, 0) == 0, kill(owner.processIdentifier, SIGKILL) == 0
    else { throw Failure("Fixture processes never started") }
    killed = true
    owner.waitUntilExit()
    try waitUntil("force quit with " + resistance) {
      kill(relayPID, 0) == -1 && errno == ESRCH && kill(watchdogPID, 0) == -1 && errno == ESRCH
    }
    print("Owner force quit (" + resistance + "): relay and watchdog exited in " + String(describing: start.duration(to: .now)))
  }

  static func runOwner(directory: URL, resistance: String) throws {
    let relayScript = #"""
      if [ "$2" = ignore-term ]; then trap '' TERM; fi
      echo "$$" >"$1"
      exec /bin/sleep 60
      """#
    let relay = ClassroomRelayWatchdog(executable: "/bin/sh", arguments: ["-c", relayScript, "fixture",
      directory.appendingPathComponent("relay").path, resistance], output: Pipe(), graceSeconds: 1)
    try relay.process.run()
    try String(relay.process.processIdentifier).write(to: directory.appendingPathComponent("watchdog"), atomically: true, encoding: .utf8)
    relay.process.waitUntilExit()
    withExtendedLifetime(relay) {}
  }

  static func readPID(_ filename: String, in directory: URL) throws -> pid_t {
    let url = directory.appendingPathComponent(filename)
    var pid: pid_t?
    try waitUntil(filename + " PID") {
      if let value = try? String(contentsOf: url, encoding: .utf8) {
        pid = pid_t(value.trimmingCharacters(in: .whitespacesAndNewlines))
      }
      return (pid ?? 0) > 1
    }
    guard let pid else { throw Failure("Missing " + filename + " PID") }
    return pid
  }

  static func waitUntil(_ detail: String, predicate: () -> Bool) throws {
    let end = ContinuousClock.now.advanced(by: .seconds(6))
    while !predicate() {
      guard ContinuousClock.now < end else { throw Failure("Timed out waiting for " + detail) }
      Thread.sleep(forTimeInterval: 0.025)
    }
  }
}
