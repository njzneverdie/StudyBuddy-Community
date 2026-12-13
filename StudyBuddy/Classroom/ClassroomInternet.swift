import Combine
import Foundation

@MainActor
final class ClassroomInternet: ObservableObject {
  @Published private(set) var origin: URL?
  @Published private(set) var isStarting = false
  @Published private(set) var message: String?
  @Published private(set) var isCoolingDown = false

  private var port: UInt16?
  private var secret: String?
  private var resumable = false
  private var relay: ClassroomRelayWatchdog?
  private var startup: Task<Void, Never>?
  private var registration: Task<Void, Never>?
  private var retry: Task<Void, Never>?
  private var generation = UUID()
  private var recentOutput = ""
  private var retryDelay = 0
  private var cooldownUntil: Date?
  private let cooldownFile: URL?
  private let relayExecutables: [String]
  private let rules = ClassroomRules.shared
  private let directory: ClassroomRegistration
  private let closeJournal: ClassroomCloseJournal
  private let presence: ClassroomPresenceReporter

  // Only the actual application opts into a persistent journal. Standalone hosts stay in memory.
  init(journalDirectory: URL? = nil, relayExecutables: [String] = ["/opt/homebrew/bin/cloudflared", "/usr/local/bin/cloudflared"],
       registrationSession: URLSession? = nil) {
    self.relayExecutables = relayExecutables
    cooldownFile = journalDirectory?.appendingPathComponent("relay-retry.json")
    if let cooldownFile, let data = try? Data(contentsOf: cooldownFile) {
      cooldownUntil = try? JSONDecoder().decode(Date.self, from: data)
    }
    let registration = ClassroomRegistration(session: registrationSession)
    directory = registration
    let observer = ClassroomTransport()
    presence = ClassroomPresenceReporter { code in
      guard let room = ClassroomAddress(input: code) else { return }
      let watch = ClassroomRequest(code: code, memberID: UUID(), credential: "", name: nil,
                                   action: .watch, sequence: 0)
      _ = try? await observer.send(watch, to: room)
    }
    closeJournal = ClassroomCloseJournal(directory: journalDirectory, retryDelay: .seconds(ClassroomRules.shared.tunnelRetrySeconds)) { secret in
      await registration.update(action: "close", code: ClassroomCode.roomCode(for: secret), secret: secret, origin: nil) != nil
    }
  }

  func hostSeatsChanged(_ seats: [ClassroomSeat]) { presence.update(seats) }

  func recoverAbandonedRooms(preserving savedSecret: String?) {
    guard rules.hasDirectory else { return }
    closeJournal.recover(preserving: savedSecret)
  }

  func prepareToClose(secret: String) throws {
    guard rules.hasDirectory else { return }
    try closeJournal.prepareToClose(secret)
  }

  func finishClose(secret: String) {
    if self.secret == secret { suspend() }
    if rules.hasDirectory { closeJournal.finishClose(secret) }
  }

  func prepareForTermination(then reply: @escaping @MainActor () -> Void) -> Bool {
    suspend()
    return closeJournal.replyWhenClosed(within: Double(rules.directoryRequestSeconds), then: reply)
  }

  func start(port: UInt16, secret: String, resumable: Bool = false) {
    guard rules.hasDirectory else {
      message = "尚未設定教室服務，請依安裝指南設定後重新建置。"
      return
    }
    guard port != 0 else { return }
    if self.port == port, self.secret == secret, self.resumable == resumable, isStarting || origin != nil { return }
    if self.secret != secret { suspend() }
    self.port = port
    self.secret = secret
    self.resumable = resumable
    launch()
  }

  private func launch() {
    if let until = cooldownUntil, until > Date() {
      if !isCoolingDown { waitForProvider(until: until) }
      return
    }
    clearAttempt()
    guard let port, secret != nil else { return }
    guard let tool = relayExecutables.first(where: FileManager.default.isExecutableFile(atPath:)) else {
      message = "房主的 Mac 需要先安裝 cloudflared。安裝後按「重試連線」。"
      return
    }
    let token = generation
    let output = Pipe()
    let relayGrace = rules.tunnelGraceSeconds
    let arguments = ["tunnel", "--no-autoupdate", "--metrics", "127.0.0.1:0",
      "--grace-period", String(relayGrace) + "s", "--protocol", "http2", "--edge-ip-version", "4",
      "--url", "http://127.0.0.1:" + String(port)]
    let relay = ClassroomRelayWatchdog(executable: tool, arguments: arguments, output: output,
      graceSeconds: relayGrace + 1)
    self.relay = relay
    isStarting = true
    message = nil
    do { try relay.process.run() }
    catch { reconnect(); return }
    // EOF follows the final diagnostic even when the child prints 429 and exits immediately.
    // A separate Process.terminationHandler would race the last pipe read.
    Self.readOutput(output.fileHandleForReading) { [weak self] chunk in
      guard let self, generation == token else { return }
      if let chunk { received(chunk, token: token) }
      else if let until = Self.providerCooldown(in: recentOutput, minimum: rules.tunnelMaxRetrySeconds) {
        cooldownUntil = until
        if let cooldownFile {
          try? FileManager.default.createDirectory(at: cooldownFile.deletingLastPathComponent(),
            withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
          try? JSONEncoder().encode(until).write(to: cooldownFile, options: .atomic)
        }
        waitForProvider(until: until)
      } else { reconnect() }
    }
    setStartupDeadline(token)
  }

  private static func readOutput(_ handle: FileHandle, deliver: @escaping @MainActor @Sendable (String?) -> Void) {
    DispatchQueue.global(qos: .utility).async {
      while true {
        let data = handle.availableData
        let chunk = data.isEmpty ? nil : String(decoding: data, as: UTF8.self)
        DispatchQueue.main.async { deliver(chunk) }
        if data.isEmpty { return }
      }
    }
  }

  private func setStartupDeadline(_ token: UUID) {
    startup?.cancel()
    startup = Task { [weak self, rules] in
      do { try await Task.sleep(for: .seconds(rules.tunnelStartupSeconds)) } catch { return }
      guard let self, generation == token, isStarting else { return }
      reconnect()
    }
  }

  private func received(_ chunk: String, token: UUID) {
    guard generation == token, let secret else { return }
    recentOutput = String((recentOutput + chunk).suffix(12000))
    guard registration == nil else { return }
    let domain = NSRegularExpression.escapedPattern(for: rules.tunnelDomain)
    guard let range = recentOutput.range(of: "https://[a-z0-9-]+\\." + domain + "\\b", options: .regularExpression),
          let url = URL(string: String(recentOutput[range])) else { return }
    let code = ClassroomCode.roomCode(for: secret)
    // Durable rooms survive disconnected relays and process death. Only an explicit close
    // creates their journal entry, even when performed before the first publication.
    do { if !resumable { try closeJournal.track(secret) } }
    catch {
      clearAttempt()
      message = "無法儲存教室的復原資料。請確認 Mac 的儲存空間後再試。"
      return
    }
    setStartupDeadline(token)
    registration = Task { [weak self, directory, rules, resumable] in
      while !Task.isCancelled {
        let registered = await directory.update(action: "publish", code: code, secret: secret, origin: url, resumable: resumable)
        guard let self, generation == token else { return }
        if let registered {
          presence.useRoom(registered.widgetPush == true ? code : nil)
          // The directory first makes a real watch request from outside the host's network.
          origin = url
          isStarting = false
          message = nil
          retryDelay = 0
          startup?.cancel()
          startup = nil
        } else if origin != nil {
          origin = nil
          isStarting = true
          message = "正在重新接通教室，房間碼會保留。"
          // DNS or the directory can briefly fail despite a healthy tunnel. Keep validating
          // the same origin for one startup window before replacing an unresponsive relay.
          setStartupDeadline(token)
        }
        do { try await Task.sleep(for: .seconds(registered != nil ? rules.directoryRenewSeconds : rules.displayRefreshSeconds)) }
        catch { return }
      }
    }
  }

  static func providerCooldown(in output: String, minimum: Int, now: Date = Date()) -> Date? {
    let matchOptions: String.CompareOptions = [.caseInsensitive, .regularExpression]
    guard output.range(of: #"(?:quick tunnel provisioning failed with status|failed to request quick tunnel[^\n]*status(?: code)?[ :=]+)\s*429\b"#, options: matchOptions) != nil else { return nil }
    let earliest = now.addingTimeInterval(Double(minimum))
    guard let label = output.range(of: #"(?m)^[ \t]*retry-after:[ \t]*"#, options: matchOptions),
          let raw = output[label.upperBound...].split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).first else { return earliest }
    let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if !value.isEmpty, value.allSatisfy({ $0.isASCII && $0.isNumber }), let seconds = Int32(value) {
      return max(earliest, now.addingTimeInterval(Double(seconds)))
    }
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.timeZone = TimeZone(secondsFromGMT: 0)
    format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
    return max(earliest, format.date(from: value) ?? earliest)
  }

  private func waitForProvider(until: Date) {
    clearAttempt()
    isCoolingDown = true
    message = "Cloudflare 暫時限制建立教室通道。會在 " + until.formatted(date: .omitted, time: .standard) + " 自動重試，原房間碼會保留。"
    let token = generation
    retry = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(max(0, until.timeIntervalSinceNow))) } catch { return }
      guard let self, generation == token else { return }
      isCoolingDown = false
      launch()
    }
  }

  private func reconnect() {
    clearAttempt()
    guard port != nil else { return }
    retryDelay = min(rules.tunnelMaxRetrySeconds, max(rules.tunnelRetrySeconds, retryDelay * 2))
    message = "暫時連不上教室，會在 " + String(retryDelay) + " 秒後自動重試。"
    let token = generation, wait = retryDelay
    retry = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(wait)) } catch { return }
      guard let self, generation == token else { return }
      launch()
    }
  }

  private func clearAttempt() {
    presence.useRoom(nil)
    generation = UUID()
    retry?.cancel(); retry = nil
    startup?.cancel(); startup = nil
    registration?.cancel(); registration = nil
    relay?.stop()
    relay = nil
    isCoolingDown = false
    origin = nil; isStarting = false; recentOutput = ""
  }

  func suspend() {
    clearAttempt()
    closeJournal.closeActive()
    port = nil; secret = nil; resumable = false; retryDelay = 0; message = nil
  }
}
