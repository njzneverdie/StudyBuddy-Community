import Darwin
import Foundation

@main
@MainActor
struct Checks {
  struct Failure: Error, CustomStringConvertible { let description: String }

  static func require(_ condition: Bool, _ message: String) throws {
    guard condition else { throw Failure(description: message) }
  }

  static func ready(_ host: ClassroomHost) async throws -> String {
    for _ in 0..<150 {
      if let code = host.code, host.port != nil { return code }
      if host.errorMessage != nil { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    throw Failure(description: host.errorMessage ?? "Listener did not start")
  }

  static func send(_ request: ClassroomRequest, to host: ClassroomHost) async throws -> (Int, ClassroomResponse) {
    guard let port = host.port, let url = URL(string: "http://127.0.0.1:\(port)" + ClassroomRules.shared.path)
    else { throw Failure(description: "Missing listener") }
    var http = URLRequest(url: url, timeoutInterval: 3)
    http.httpMethod = "POST"
    http.setValue("application/json", forHTTPHeaderField: "Content-Type")
    http.httpBody = try JSONEncoder().encode(request)
    let (data, response) = try await URLSession.shared.data(for: http)
    return ((response as? HTTPURLResponse)?.statusCode ?? 0, try JSONDecoder().decode(ClassroomResponse.self, from: data))
  }

  static func main() async throws {
    let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let directory = root.appendingPathComponent("session")
    let filename = directory.appendingPathComponent("active-classroom.json")
    let marker = root.appendingPathComponent("verified-code")
    let host = ClassroomHost(directory: directory)
    let files = FileManager.default
    let mode = CommandLine.arguments[2]
    if mode == "contender" {
      try require(!host.restoreIfNeeded() && host.recoveryBlocked, "second process cannot acquire active room")
      host.open()
      try require(host.directorySecret == nil && !host.close(), "non-owner cannot reset room")
      return
    }

    // Synthetic credentials and a disposable room are confined to the test directory.
    let id = UUID(uuidString: "deadbeef-0000-4000-8000-000000000001")!
    let credential = String(repeating: "unit-fixture-", count: 4)
    func request(_ code: String, _ action: ClassroomAction, _ sequence: Int,
                 _ token: String? = nil) -> ClassroomRequest {
      ClassroomRequest(code: code, memberID: id, credential: token ?? credential, name: "Reader",
                       action: action, sequence: sequence)
    }
    switch mode {
    case "suspend", "crash":
      try require(!host.restoreIfNeeded() && !host.recoveryBlocked, "unused room directory")
      host.open()
      let code = try await ready(host)
      try code.write(to: marker, atomically: true, encoding: .utf8)
      try require(try await send(request(code, .join, 1), to: host).0 == 200, "network join succeeded")
      try require(host.submit(request(code, .away, 2)).error == nil, "away succeeded")

      let contender = Process()
      contender.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
      contender.arguments = [root.path, "contender"]
      try contender.run()
      contender.waitUntilExit()
      try require(contender.terminationStatus == 0, "second process should fail safely")
      if mode == "crash" { Darwin._exit(0) }
      host.suspend()
    case "restore":
      try require(host.restoreIfNeeded(), "room found on relaunch")
      let code = try await ready(host)
      try require(code == String(contentsOf: marker, encoding: .utf8), "original code restored")
      try require(host.seats.count == 1 && host.seats[0].id == id && host.seats[0].isAway,
                  "original desk and away state restored")
      try require(host.submit(request(code, .back, 3, String(repeating: "other", count: 10))).error == "unauthorized",
                  "credentials enforced after relaunch")
      try require(host.submit(request(code, .back, 1)).error == "stale", "sequence retained")
      try require(try await send(request(code, .poll, 2), to: host).1.seats.first?.isAway == true, "away remains reserved")
      try require(host.submit(request(code, .back, 3)).seats.first?.isAway == false, "original phone may return")
      try require(host.close(), "explicit close persisted")
      try require(!host.restoreIfNeeded() && !host.recoveryBlocked && !files.fileExists(atPath: filename.path),
                  "explicitly closed room stays closed")
      print("PASS original invitation, credentials, seat, explicit away, ordering and explicit close after relaunch")
    case "faults":
      host.open()
      let code = try await ready(host)
      for (url, mode) in [(directory, 0o700), (filename, 0o600)] {
        let attrs = try files.attributesOfItem(atPath: url.path)
        try require((attrs[.posixPermissions] as? NSNumber)?.intValue == mode, "private file permissions")
      }
      let backup = root.appendingPathComponent("original")
      try files.moveItem(at: filename, to: backup)
      try files.createDirectory(at: filename, withIntermediateDirectories: false)
      let failure = try await send(request(code, .join, 1), to: host)
      try require(failure.0 == 503 && failure.1.error == "temporarilyUnavailable" && host.seats.isEmpty,
                  "failed write leaves member unacknowledged and absent")
      try require(!host.close() && host.code == code, "failed close keeps room running")
      try files.removeItem(at: filename)
      try files.moveItem(at: backup, to: filename)
      try require(host.submit(request(code, .join, 1)).seats.count == 1, "retry commits only once")
      let speakerToken = UUID().uuidString
      let offer = host.submit(request(code, .pairing, 1))
      var claim = request(code, .claimSpeaker, 1, speakerToken)
      claim.pairingCode = offer.pairingCode
      try require(offer.pairingCode != nil && host.submit(claim).error == nil, "speaker was paired")
      let pulse = request(code, .studyPulse, 0, speakerToken)
      host.listenerFailed("fixture")
      try require(host.port == nil && host.code == code && host.seats.first?.id == id, "listener stopped, room retained")
      try require(host.submit(pulse).error == "temporarilyUnavailable", "offline room preserves Mac pairing")
      host.open()
      try require(try await ready(host) == code && host.submit(pulse).error == nil, "paired Mac resumed without a new PIN")
      try require(host.submit(request(code, .leave, 2)).error == nil && host.submit(pulse).error == "notMember",
                  "genuine departure revokes pairing")

      host.suspend()
      try require(host.submit(pulse).error == "invalidRoom", "no local room accepts local pulses")
      let invalid = Data("corrupt fixture".utf8)
      try invalid.write(to: filename)
      try require(!host.restoreIfNeeded() && host.recoveryBlocked, "failed decoding blocks recovery")
      host.open()
      try require(host.directorySecret == nil && !host.close(), "corrupt state cannot be reset implicitly")
      try require(Data(contentsOf: filename) == invalid, "original bytes retained")
      print("PASS private files, failed write and close, successful retry, pairing across listener outage, actual departure and corrupt-file preservation")
    default:
      throw Failure(description: "Unknown mode")
    }
  }
}
