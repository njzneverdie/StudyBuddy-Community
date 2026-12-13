import AppKit
import Darwin

// A .room belongs to a transient host. A .intent records an explicit close of a durable host.
// Both are locked until acknowledgement or process exit. Older clients only inspect .room.
@MainActor
final class ClassroomCloseJournal {
  typealias CloseRoom = @MainActor (String) async -> Bool
  private final class Record {
    let secret: String
    let url: URL?
    let file: FileHandle?
    init(secret: String, url: URL? = nil, file: FileHandle? = nil) {
      self.secret = secret
      self.url = url
      self.file = file
    }
  }

  private let directory: URL?
  private let closeRoom: CloseRoom
  private let retryDelay: Duration
  private var active: Record?
  private var prepared: Record?
  private var pending: [UUID: Task<Void, Never>] = [:]

  init(directory: URL?, retryDelay: Duration, closeRoom: @escaping CloseRoom) {
    self.directory = directory
    self.retryDelay = retryDelay
    self.closeRoom = closeRoom
  }

  deinit { for task in pending.values { task.cancel() } }

  func track(_ secret: String) throws {
    if active?.secret == secret { return }
    closeActive()
    active = try record(secret, extension: "room")
  }

  func prepareToClose(_ secret: String) throws {
    if prepared?.secret == secret || active?.secret == secret { return }
    // A failed host snapshot removal can leave an intent here for the same room to retry.
    guard prepared == nil else { throw POSIXError(.EBUSY) }
    prepared = try record(secret, extension: "intent")
  }

  func finishClose(_ secret: String) {
    if let record = prepared, record.secret == secret {
      prepared = nil
      enqueue(record)
    } else if active?.secret == secret {
      closeActive()
    }
  }

  private func record(_ secret: String, extension suffix: String) throws -> Record {
    guard let directory else { return Record(secret: secret) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
    let url = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension(suffix)
    let descriptor = Darwin.open(url.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_EXLOCK | O_CLOEXEC | O_NONBLOCK, 0o600)
    guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    do {
      try file.write(contentsOf: Data(secret.utf8))
      try file.synchronize()
      return Record(secret: secret, url: url, file: file)
    } catch {
      _ = unlink(url.path)
      throw error
    }
  }

  // Call after acquiring the host store's exclusive lock and reading its saved identity.
  func recover(preserving savedSecret: String? = nil) {
    guard let directory,
          let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
    for url in files where ["room", "intent"].contains(url.pathExtension) && UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil {
      let descriptor = Darwin.open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_EXLOCK | O_CLOEXEC)
      guard descriptor >= 0 else { continue }
      let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
      var info = stat()
      guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1 else { continue }
      do {
        // A process killed midway through track() cannot have reached publication.
        guard info.st_size == 64,
              let data = try file.read(upToCount: 65), data.count == 64,
              data.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
          _ = unlink(url.path)
          continue
        }
        let secret = String(decoding: data, as: UTF8.self)
        if secret == savedSecret {
          // The host still exists. A crash before the snapshot was removed aborted its close.
          _ = unlink(url.path)
        } else {
          enqueue(Record(secret: secret, url: url, file: file))
        }
      } catch { continue }
    }
  }

  func closeActive() {
    guard let record = active else { return }
    active = nil
    enqueue(record)
  }

  var hasPending: Bool { !pending.isEmpty }

  // Wait only until the local deadline, even if the network request itself stalls.
  func waitForClosures(upTo limit: Duration) async {
    let clock = ContinuousClock(), deadline = clock.now.advanced(by: limit)
    while hasPending, clock.now < deadline {
      let next = min(deadline, clock.now.advanced(by: .milliseconds(50)))
      do { try await clock.sleep(until: next) } catch { return }
    }
  }

  func replyWhenClosed(within seconds: TimeInterval, then reply: @escaping @MainActor () -> Void) -> Bool {
    guard hasPending else { return false }
    var pendingReply: (@MainActor () -> Void)? = reply
    let finish = {
      let callback = pendingReply
      pendingReply = nil
      callback?()
    }
    // AppKit can run a nested modal loop while quitting. When termination was initiated
    // inside a main-queue handler, that loop cannot run another main-queue Task.
    let deadline = Timer(timeInterval: seconds, repeats: false) { _ in
      MainActor.assumeIsolated { finish() }
    }
    RunLoop.main.add(deadline, forMode: .common)
    RunLoop.main.add(deadline, forMode: .modalPanel)
    Task {
      await waitForClosures(upTo: .seconds(seconds))
      deadline.invalidate()
      finish()
    }
    return true
  }

  private func enqueue(_ record: Record) {
    let id = UUID()
    pending[id] = Task { [weak self, closeRoom, retryDelay] in
      while !Task.isCancelled {
        if await closeRoom(record.secret) {
          // Keep the lock until the acknowledged room has disappeared from the journal.
          let removed = record.url.map { unlink($0.path) == 0 || errno == ENOENT } ?? true
          if removed {
            self?.pending[id] = nil
            return
          }
        }
        do { try await Task.sleep(for: retryDelay) } catch { return }
      }
    }
  }
}
