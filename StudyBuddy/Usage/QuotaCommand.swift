import Darwin
import Foundation

// Both CLIs exchange one JSON message per line. Call this on a background task.
final class QuotaCommand {
  enum Failure: LocalizedError {
    case timedOut, unavailable, oversized

    var errorDescription: String? {
      switch self {
      case .timedOut: "用量查詢逾時，請稍後再試。"
      case .unavailable: "無法與本機的用量服務連線，請確認已登入後再試。"
      case .oversized: "用量服務傳回的資料過大，請更新用戶端後再試。"
      }
    }
  }

  private let input = Pipe()
  private let output = Pipe()
  private let process = Process()
  private let deadline: TimeInterval
  private var buffer = Data()
  private var bytesRead = 0

  private init(timeout: TimeInterval) {
    deadline = ProcessInfo.processInfo.systemUptime + timeout
  }

  static func run<T>(executable: URL, arguments: [String], environment: [String: String],
                     directory: URL, timeout: TimeInterval,
                     _ body: (QuotaCommand) throws -> T) throws -> T {
    try Task.checkCancellation()
    let command = QuotaCommand(timeout: timeout)
    let process = command.process
    process.executableURL = executable
    process.arguments = arguments
    process.environment = environment
    process.currentDirectoryURL = directory
    process.standardInput = command.input
    process.standardOutput = command.output
    process.standardError = FileHandle.nullDevice
    guard fcntl(command.input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
      throw Failure.unavailable
    }
    do { try process.run() } catch { throw Failure.unavailable }
    defer { command.stop() }
    return try body(command)
  }

  func send(_ line: String) throws {
    try Task.checkCancellation()
    do { try input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8)) }
    catch { throw Failure.unavailable }
  }

  func nextLine() throws -> Data {
    let descriptor = output.fileHandleForReading.fileDescriptor
    var bytes = [UInt8](repeating: 0, count: 8192)
    while true {
      try Task.checkCancellation()
      let remaining = deadline - ProcessInfo.processInfo.systemUptime
      guard remaining > 0 else { throw Failure.timedOut }
      if let newline = buffer.firstIndex(of: 10) {
        let line = Data(buffer[..<newline])
        buffer.removeSubrange(...newline)
        return line
      }
      var fd = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
      let ready = poll(&fd, 1, Int32(min(remaining * 1000 + 1, 200)))
      if ready == 0 || (ready < 0 && errno == EINTR) { continue }
      guard ready > 0 else { throw Failure.unavailable }
      let count = Darwin.read(descriptor, &bytes, bytes.count)
      if count < 0 && errno == EINTR { continue }
      guard count > 0 else { throw Failure.unavailable }
      bytesRead += count
      guard bytesRead <= 512 * 1024 else { throw Failure.oversized }
      buffer.append(contentsOf: bytes.prefix(count))
    }
  }

  private func stop() {
    // Give the CLI an EOF so it can close its own helpers before terminating it.
    try? input.fileHandleForWriting.close()
    for _ in 0..<10 where process.isRunning { usleep(10_000) }
    if process.isRunning { process.terminate() }
    for _ in 0..<10 where process.isRunning { usleep(10_000) }
    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
  }
}
