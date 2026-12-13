#if !STUDYBUDDY_PERSONAL
import CryptoKit
import Darwin
import Foundation
#if os(iOS)
import WidgetKit
#endif

// Both processes use this one device-local journal. Only the phone can set the
// current seat. The proof authorizes widget subscription changes on that seat only.
struct ClassroomWidgetSubscription {
  struct Scope: Codable, Equatable {
    let code: String
    let memberID: UUID
    let proof: String

    init?(address: ClassroomAddress, memberID: UUID, credential: String) {
      guard address.remoteURL == nil, !credential.isEmpty else { return nil }
      code = address.code
      self.memberID = memberID
      let digest = SHA256.hash(data: Data(("StudyBuddy.widget.proof.v1/" + credential).utf8))
      proof = digest.map { String(format: "%02x", $0) }.joined()
    }
  }

  struct Delivery: Equatable {
    let scope: Scope
    let enrollment: ClassroomWidgetEnrollment

    var wakeID: String { ClassroomWidgetSubscription.wakeID(scope, enrollment.version) }

    func request() throws -> URLRequest {
      let rules = ClassroomRules.shared
      guard rules.hasDirectory else { throw URLError(.unsupportedURL) }
      let url = rules.directoryURL.appendingPathComponent("v1/directory")
      var query = URLRequest(url: url, timeoutInterval: TimeInterval(rules.directoryRequestSeconds))
      query.httpMethod = "POST"
      query.setValue("application/json", forHTTPHeaderField: "Content-Type")
      query.setValue(scope.proof, forHTTPHeaderField: "X-StudyBuddy-Widget-Proof")
      query.setValue(enrollment.headerToken, forHTTPHeaderField: "X-StudyBuddy-Widget-Token")
      query.setValue(String(enrollment.version), forHTTPHeaderField: "X-StudyBuddy-Widget-Version")
      query.httpBody = try JSONEncoder().encode(["action": "widgetSubscription", "code": scope.code,
                                                "memberID": scope.memberID.uuidString])
      return query
    }
  }

  private struct State: Codable, Equatable {
    var scope: Scope?
    var version = 0
    var fingerprint: Data?
    var delivered = false
  }

  let directory: URL?

  private static func wakeID(_ scope: Scope, _ version: Int) -> String {
    let binding = "StudyBuddy.widget.wake.v1/" + scope.code + "/" + scope.memberID.uuidString + "/" + scope.proof + "/" + String(version)
    return SHA256.hash(data: Data(binding.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  #if os(iOS)
  static let shared = Self(directory: FileManager.default.containerURL(
    forSecurityApplicationGroupIdentifier: PhoneRules.shared.group)?.appendingPathComponent("Library/WidgetSubscription", isDirectory: true))
  #endif

  private func transaction<T>(_ change: (inout State) -> T) throws -> T {
    guard var directory else { throw CocoaError(.fileNoSuchFile) }
    let fm = FileManager.default
    if !fm.fileExists(atPath: directory.path) {
      try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                             attributes: [.posixPermissions: 0o700, .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
    }
    if try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup != true {
      var flags = URLResourceValues()
      flags.isExcludedFromBackup = true
      try directory.setResourceValues(flags)
    }
    let fd = open(directory.appendingPathComponent("lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw POSIXError(.EIO) }
    defer { close(fd) }
    guard flock(fd, LOCK_EX) == 0 else { throw POSIXError(.EIO) }
    defer { flock(fd, LOCK_UN) }
    let url = directory.appendingPathComponent("state.json")
    var state: State
    do { state = try JSONDecoder().decode(State.self, from: Data(contentsOf: url)) }
    catch let error as CocoaError where error.code == .fileReadNoSuchFile { state = State() }
    let original = state
    let result = change(&state)
    if state != original {
      try JSONEncoder().encode(state).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    return result
  }

  func setScope(_ scope: Scope?) {
    _ = try? transaction { state in
      if state.scope != scope {
        state.scope = scope
        state.delivered = false
      }
    }
  }

  var version: Int? { try? transaction { $0.version } }

  func record(_ token: String, expectedVersion: Int? = nil, at now: Date = Date()) -> ClassroomWidgetEnrollment? {
    try? transaction { state in
      if let expectedVersion, state.version != expectedVersion { return nil }
      let fingerprint = Data(SHA256.hash(data: Data(token.utf8)))
      if fingerprint != state.fingerprint {
        state.fingerprint = fingerprint
        state.version = max(Int(now.timeIntervalSince1970 * 1000), state.version + 1)
        state.delivered = false
      }
      return ClassroomWidgetEnrollment(token: token, version: state.version)
    }
  }

  func callback(token: Data, installed: Bool) -> Delivery? {
    guard ClassroomRules.shared.hasDirectory, !installed || !token.isEmpty else { return nil }
    let value = installed ? token.map { String(format: "%02x", $0) }.joined() : ""
    guard let enrollment = record(value) else { return nil }
    return pending(enrollment)
  }

  private func pending(_ enrollment: ClassroomWidgetEnrollment) -> Delivery? {
    try? transaction { state in
      guard let scope = state.scope, !state.delivered, state.version == enrollment.version,
            state.fingerprint == Data(SHA256.hash(data: Data(enrollment.token.utf8))) else { return nil }
      return Delivery(scope: scope, enrollment: enrollment)
    }
  }

  func deliver(_ delivery: Delivery, send: (URLRequest) async throws -> Bool) async {
    guard pending(delivery.enrollment) == delivery,
          (try? await send(delivery.request())) == true else { return }
    _ = try? transaction { state in
      if state.scope == delivery.scope && state.version == delivery.enrollment.version { state.delivered = true }
    }
  }

  // Retry an interrupted callback only for its original token revision. An unavailable
  // WidgetKit token is unknown. An explicit last-widget removal needs no token lookup.
  func retry(wakeID: String? = nil, readToken: () async -> Data?, send: (URLRequest) async throws -> Bool) async {
    guard ClassroomRules.shared.hasDirectory, let state = try? transaction({ $0 }),
          let scope = state.scope, !state.delivered, state.fingerprint != nil,
          wakeID == nil || wakeID == Self.wakeID(scope, state.version) else { return }
    let token: String
    if state.fingerprint == Data(SHA256.hash(data: Data())) { token = "" }
    else {
      guard let data = await readToken(), !data.isEmpty else { return }
      token = data.map { String(format: "%02x", $0) }.joined()
    }
    if let next = pending(.init(token: token, version: state.version)), next.scope == state.scope {
      await deliver(next, send: send)
    }
  }

  #if os(iOS)
  @MainActor static func send(_ query: URLRequest) async throws -> Bool {
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForResource = TimeInterval(ClassroomRules.shared.directoryRequestSeconds)
    config.httpShouldSetCookies = false
    let session = URLSession(configuration: config, delegate: ClassroomNoRedirects(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    let (data, response) = try await session.data(for: query)
    return (response as? HTTPURLResponse)?.statusCode == 200 &&
      (try? JSONDecoder().decode([String: Bool].self, from: data)["ok"]) == true
  }
  #endif
}
#endif
