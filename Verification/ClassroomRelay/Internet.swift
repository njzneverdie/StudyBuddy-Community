import Foundation

// All directory responses are local fixtures. The fake relay only writes to stdout.
private final class DirectoryStub: URLProtocol {
  static let lock = NSLock()
  private static var statuses: [Int] = []
  private static var fallback = 503

  static func reply(_ statuses: [Int], then fallback: Int) {
    lock.withLock { self.statuses = statuses; self.fallback = fallback }
  }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    let status = Self.lock.withLock { Self.statuses.isEmpty ? Self.fallback : Self.statuses.removeFirst() }
    let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(#"{"ok":true}"#.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}

@main @MainActor
struct RelayInternetChecks {
  struct Failure: Error { let detail: String }

  static func expect(_ condition: Bool, _ detail: String) throws {
    if !condition { throw Failure(detail: detail) }
  }

  static func eventually(_ detail: String, _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(10))
    while !condition() {
      guard ContinuousClock.now < deadline else { throw Failure(detail: detail) }
      try await Task.sleep(for: .milliseconds(15))
    }
  }

  static func main() async throws {
    let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let tool = root.appendingPathComponent("relay"), count = root.appendingPathComponent("attempts")
    let state = root.appendingPathComponent("journal", isDirectory: true)
    let secret = String(repeating: "e", count: 64)
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [DirectoryStub.self]
    let session = URLSession(configuration: config)
    func internet() -> ClassroomInternet {
      ClassroomInternet(journalDirectory: state, relayExecutables: [tool.path], registrationSession: session)
    }
    func writeRelay(_ script: String) throws {
      try ("#!/bin/sh\ncd \"$(dirname \"$0\")\"\necho attempt >>attempts\n" + script)
        .write(to: tool, atomically: true, encoding: .utf8)
      try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
    }
    func launches() -> Int {
      (try? String(contentsOf: count, encoding: .utf8).split(whereSeparator: \.isNewline).count) ?? 0
    }

    let now = Date(timeIntervalSince1970: 0)
    func delay(_ log: String) -> TimeInterval? {
      ClassroomInternet.providerCooldown(in: log, minimum: 90, now: now)?.timeIntervalSince(now)
    }
    let limited = "quick tunnel provisioning failed with status 429"
    try expect(delay(limited) == 90 && delay(limited + "\nRetry-After: 1") == 90, "configured cooldown floor")
    try expect(delay(limited + "\nRetry-After: 301") == 301, "longer seconds hint")
    try expect(delay(limited + "\nRetry-After: Thu, 01 Jan 1970 00:04:00 GMT") == 240, "HTTP date hint")
    try expect(delay("origin logs for 429 seats") == nil && delay(limited + "\nRetry-After: invalid") == 90,
               "ambiguous diagnostics")

    try writeRelay("printf 'quick tunnel provisioning failed with status 4' >&2\nprintf '29\\n' >&2\nexit 1\n")
    var first: ClassroomInternet? = internet()
    first?.start(port: 1, secret: secret, resumable: true)
    try await eventually("lost final 429 on immediate child exit") { first?.isCoolingDown == true }
    for _ in 0..<10 { first?.start(port: 1, secret: secret, resumable: true) }
    first?.suspend()
    first = nil
    let restored = internet()
    restored.start(port: 1, secret: secret, resumable: true)
    try expect(restored.isCoolingDown && restored.message?.contains("Cloudflare") == true, "restart forgot cooldown")
    try await Task.sleep(for: .milliseconds(150))
    try expect(launches() == 1, "manual retry bypassed provider deadline")

    try writeRelay("echo https://isolated-relay.trycloudflare.com\nexec /bin/sleep 60\n")
    DirectoryStub.reply([503,200,503], then: 200)
    try await eventually("did not reconnect automatically after cooldown and initial DNS failure") { restored.origin != nil }
    try expect(launches() == 2, "rotated tunnel during initial validation")
    try await eventually("did not mark temporarily unreachable") { restored.origin == nil && restored.isStarting }
    try await eventually("did not recover from temporary renewal failure") { restored.origin != nil }
    try expect(launches() == 2, "rotated tunnel after a single failed renewal")
    DirectoryStub.reply([], then: 503)
    try await eventually("unresponsive tunnel was kept forever") { launches() == 3 }
    restored.suspend()
    print("PASS relay cooldown, ordered exit diagnostics, manual retry, restart, Retry-After, transient DNS/renewal and sustained validation failure.")
  }
}
