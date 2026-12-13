import Combine
import Foundation

@MainActor
final class ClassroomHost: ObservableObject {
  private(set) var directorySecret: String?
  private(set) var recoveryBlocked = false
  private let storage: ClassroomSessionFile?
  @Published private(set) var code: String?
  @Published private(set) var port: UInt16?
  @Published private(set) var seats: [ClassroomSeat] = []
  @Published private(set) var errorMessage: String?

  private var server: ClassroomHTTP?
  private var roster: ClassroomRoster?
  private var expiryTimer: Timer?
  private let clock = ContinuousClock()
  private let origin = ContinuousClock.now

  private var now: TimeInterval {
    let elapsed = origin.duration(to: clock.now).components
    return Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
  }

  init(directory: URL? = nil) {
    storage = directory.map(ClassroomSessionFile.init(directory:))
  }

  private func loadSession() throws {
    guard roster == nil, let record = try storage?.read() else { return }
    let savedCode = ClassroomCode.roomCode(for: record.secret)
    let restored = try ClassroomRoster(code: savedCode, restoring: record.roster)
    directorySecret = record.secret
    roster = restored
  }

  private func recover() -> Bool {
    do {
      try loadSession()
      recoveryBlocked = false
      return true
    } catch {
      recoveryBlocked = true
      errorMessage = "無法讀取或鎖定已儲存的教室：" + error.localizedDescription
      return false
    }
  }

  @discardableResult
  func restoreIfNeeded() -> Bool {
    guard recover(), directorySecret != nil else { return false }
    open()
    return true
  }

  func open(advertise: Bool = false) {
    guard server == nil, recover() else { return }
    errorMessage = nil
    if directorySecret == nil {
      let secret = ClassroomCode.hostSecret()
      let initial = ClassroomRoster(code: ClassroomCode.roomCode(for: secret))
      do {
        if let storage { try storage.write(secret: secret, roster: initial.snapshot) }
        directorySecret = secret
        roster = initial
      } catch {
        errorMessage = "無法儲存新教室：" + error.localizedDescription
        return
      }
    }
    guard let secret = directorySecret else { return }
    let newCode = ClassroomCode.roomCode(for: secret)
    do {
      let server = try ClassroomHTTP(advertise: advertise, code: newCode, rules: .shared) { [weak self] request in
        self?.process(request) ?? (404, ClassroomResponse(seats: [], error: "invalidRoom"))
      }
      self.server = server
      server.onReady = { [weak self, weak server] port in
        guard let self, let server, self.server === server else { return }
        self.code = newCode
        self.port = port
        self.refreshSeats()
      }
      server.onFailure = { [weak self, weak server] message in
        guard let self, let server, self.server === server else { return }
        self.listenerFailed(message)
      }
      server.start()
    } catch {
      listenerFailed(error.localizedDescription)
    }
  }

  func listenerFailed(_ message: String) {
    guard let secret = directorySecret else { return }
    stopListener()
    refreshSeats()
    code = ClassroomCode.roomCode(for: secret)
    errorMessage = "無法開啟教室：" + message
  }

  private func stopListener() {
    expiryTimer?.invalidate()
    expiryTimer = nil
    server?.stop()
    server = nil
    port = nil
  }

  func suspend() {
    stopListener()
    seats = []
    code = nil
    directorySecret = nil
    roster = nil
    storage?.release()
  }

  @discardableResult
  func close() -> Bool {
    guard !recoveryBlocked else { return false }
    if directorySecret != nil {
      do { try storage?.remove() } catch {
        errorMessage = "無法關閉已儲存的教室：" + error.localizedDescription
        return false
      }
    }
    directorySecret = nil
    suspend()
    errorMessage = nil
    return true
  }

  func submit(_ request: ClassroomRequest) -> ClassroomResponse {
    process(request).1
  }

  private func process(_ request: ClassroomRequest) -> (Int, ClassroomResponse) {
    guard let current = roster, let secret = directorySecret else {
      return (404, ClassroomResponse(seats: [], error: "invalidRoom"))
    }
    // A paired Mac can still submit locally while its room listener is offline.
    guard server != nil else {
      return (503, ClassroomResponse(seats: [], error: "temporarilyUnavailable"))
    }
    var candidate = current
    var result = candidate.apply(request, at: now)
    if let storage, result.0 == 200, ClassroomRoster.mayChangeSnapshot(request.action) {
      let snapshot = candidate.snapshot
      if snapshot != current.snapshot {
        do {
          try storage.write(secret: secret, roster: snapshot)
          errorMessage = nil
        } catch {
          errorMessage = "無法儲存教室變更：" + error.localizedDescription
          return (503, ClassroomResponse(seats: [], error: "temporarilyUnavailable"))
        }
      }
    }
    roster = candidate
    refreshSeats()
    result.1.serverTime = Date()
    return result
  }

  private func refreshSeats() {
    let timestamp = now
    let updated = roster?.seats(at: timestamp) ?? []
    if updated != seats { seats = updated }

    expiryTimer?.invalidate()
    expiryTimer = nil
    guard let deadline = roster?.nextChange(after: timestamp) else { return }
    let timer = Timer(timeInterval: max(0.01, deadline - timestamp), repeats: false) { [weak self] _ in
      Task { @MainActor in self?.refreshSeats() }
    }
    expiryTimer = timer
    RunLoop.main.add(timer, forMode: .common)
  }
}
