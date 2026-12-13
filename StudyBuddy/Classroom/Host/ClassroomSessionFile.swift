import Darwin
import Foundation

/// A dedicated private directory holds one recoverable room. The lock inode is never replaced.
final class ClassroomSessionFile {
  struct Record: Codable {
    let version: Int
    let secret: String
    let roster: ClassroomRoster.Snapshot
  }

  private let directory: URL
  private let filename = "active-classroom.json"
  private let pending = ".pending-classroom.json"
  private let maximumBytes = 16 * 1024 * 1024
  private var owner: FileHandle?
  private var folder: FileHandle?

  init(directory: URL) {
    self.directory = directory
  }

  private func systemError() -> Error {
    NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
  }

  private func check(_ file: FileHandle, kind: mode_t) throws {
    var metadata = stat()
    guard fstat(file.fileDescriptor, &metadata) == 0 else { throw systemError() }
    guard metadata.st_uid == geteuid(), metadata.st_mode & S_IFMT == kind,
          kind == S_IFDIR || metadata.st_nlink == 1 else { throw CocoaError(.fileReadNoPermission) }
    let mode: mode_t = kind == S_IFDIR ? 0o700 : 0o600
    if metadata.st_mode & 0o777 != mode {
      guard fchmod(file.fileDescriptor, mode) == 0 else { throw systemError() }
    }
  }

  private func acquire() throws -> Int32 {
    if let folder, owner != nil { return folder.fileDescriptor }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
    let fd = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { throw systemError() }
    let folder = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    try check(folder, kind: S_IFDIR)
    let lock = openat(fd, ".host.lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_EXLOCK | O_CLOEXEC, 0o600)
    guard lock >= 0 else { throw systemError() }
    let owner = FileHandle(fileDescriptor: lock, closeOnDealloc: true)
    try check(owner, kind: S_IFREG)
    // A process may have exited before its atomic rename. No client saw a successful commit.
    guard unlinkat(fd, pending, 0) == 0 || errno == ENOENT else { throw systemError() }
    self.owner = owner
    self.folder = folder
    return fd
  }

  func release() {
    owner = nil
    folder = nil
  }

  func read() throws -> Record? {
    let dir = try acquire()
    let fd = openat(dir, filename, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
    guard fd >= 0 else {
      if errno == ENOENT { return nil }
      throw systemError()
    }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    try check(file, kind: S_IFREG)
    let data = try file.read(upToCount: maximumBytes + 1) ?? Data()
    guard data.count <= maximumBytes else { throw CocoaError(.fileReadTooLarge) }
    let record = try JSONDecoder().decode(Record.self, from: data)
    guard record.version == 1, record.secret.utf8.count == 64,
          record.secret.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    return record
  }

  func write(secret: String, roster: ClassroomRoster.Snapshot) throws {
    guard let dir = folder?.fileDescriptor, owner != nil else { throw CocoaError(.fileWriteNoPermission) }
    let data = try JSONEncoder().encode(Record(version: 1, secret: secret, roster: roster))
    guard data.count <= maximumBytes else { throw CocoaError(.fileWriteOutOfSpace) }
    let fd = openat(dir, pending, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw systemError() }
    defer { unlinkat(dir, pending, 0) }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    try file.write(contentsOf: data)
    try file.synchronize()
    try file.close()
    guard renameat(dir, pending, dir, filename) == 0 else { throw systemError() }
    _ = fsync(dir)
  }

  func remove() throws {
    guard let dir = folder?.fileDescriptor, owner != nil else { throw CocoaError(.fileWriteNoPermission) }
    guard unlinkat(dir, filename, 0) == 0 else { throw systemError() }
    _ = fsync(dir)
  }
}
