import Foundation
import Darwin

/// A scene export is scoped to one receiver's explicitly authorized hardware device.
final class USBSceneShare {
  struct Consent: Codable { let device: String; let enabled: Bool }
  struct Revocation: Encodable { let format = "StudyBuddy.snapshot.unlinked.v1"; var updatedAt: Date; var revision: Int64? }
  let folder: URL
  let device: String?
  private let queue = DispatchQueue(label: "StudyBuddy.usb.scene", qos: .utility)
  private var requested: CompanionSnapshot.Values?
  private(set) var enabled = false
  var onError: ((String) -> Void)?
  var file: URL { folder.appendingPathComponent("StudyBuddy.snapshot.json") }
  var authorization: URL { folder.appendingPathComponent("StudyBuddy.scene-consent.json") }

  static func installed() -> USBSceneShare {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let folder = home.appendingPathComponent("Library/Application Support/StudyBuddy/USB")
    let plist = home.appendingPathComponent("Library/LaunchAgents/org.studybuddycommunity.StudyBuddy.USBReceiver.plist")
    var device: String?
    if let data = try? Data(contentsOf: plist),
       let job = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
       let args = job["ProgramArguments"] as? [String], args.count >= 3,
       job["Label"] as? String == "org.studybuddycommunity.StudyBuddy.USBReceiver",
       args[0] == home.appendingPathComponent("Library/Application Support/StudyBuddy/USBReceiver/USBReceiver").path,
       URL(fileURLWithPath: args[2]).deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path,
       args[1].range(of: "^(?:[a-fA-F0-9]{8}-[a-fA-F0-9]{16}|[a-fA-F0-9]{40})$", options: .regularExpression) != nil {
      device = args[1]
    }
    return USBSceneShare(folder: folder, device: device)
  }

  init(folder: URL, device: String?) {
    self.folder = folder
    self.device = device
    enabled = permitsExport()
  }

  private func privateNode(_ url: URL, type: FileAttributeType, mode: Int) -> Bool {
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return false }
    return attrs[.type] as? FileAttributeType == type && attrs[.ownerAccountID] as? Int == Int(getuid())
      && attrs[.posixPermissions] as? Int == mode
  }

  private func consent() -> Consent? {
    guard let device, privateNode(folder, type: .typeDirectory, mode: 0o700),
          privateNode(authorization, type: .typeRegular, mode: 0o600),
          let data = try? Data(contentsOf: authorization),
          let consent = try? JSONDecoder().decode(Consent.self, from: data), consent.device == device else { return nil }
    return consent
  }

  private func permitsExport() -> Bool { consent()?.enabled == true }

  // Recover only the ordering field from this hardware binding's private, completed export.
  // A disabled binding can recover its tombstone, never an obsolete pet snapshot.
  func storedRevision() -> Int64? {
    struct Header: Decodable { let format: String; let revision: Int64? }
    guard let consent = consent() else { return nil }
    let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { return nil }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? handle.close() }
    var st = stat()
    guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
          st.st_uid == getuid(), st.st_mode & 0o777 == 0o600, st.st_size <= NearbySceneWire.maximumBytes,
          let bytes = try? handle.read(upToCount: NearbySceneWire.maximumBytes + 1),
          bytes.count <= NearbySceneWire.maximumBytes,
          let header = try? JSONDecoder().decode(Header.self, from: bytes),
          header.format == (consent.enabled ? CompanionSnapshot.identifier : "StudyBuddy.snapshot.unlinked.v1") else { return nil }
    return header.revision
  }

  func setEnabled(_ flag: Bool, at date: Date = Date(), revision: Int64? = nil) throws {
    guard let device else { throw CocoaError(.fileNoSuchFile) }
    try queue.sync {
      if !FileManager.default.fileExists(atPath: folder.path) {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      }
      guard privateNode(folder, type: .typeDirectory, mode: 0o700) else { throw CocoaError(.fileWriteNoPermission) }
      // A newly bound phone can start polling as soon as its consent is written.
      // Retire any earlier phone's private snapshot before granting that access.
      if flag, consent() == nil, FileManager.default.fileExists(atPath: file.path) {
        try save(Revocation(updatedAt: date, revision: revision), to: file)
      }
      try save(Consent(device: device, enabled: flag), to: authorization)
      if !flag { try save(Revocation(updatedAt: date, revision: revision), to: file) }
    }
    enabled = flag
    requested = nil
  }

  func write(_ snapshot: CompanionSnapshot, force: Bool) {
    guard enabled, force || requested != snapshot.values else { return }
    requested = snapshot.values
    queue.async {
      do {
        guard self.permitsExport() else { return }
        try self.save(snapshot, to: self.file)
      } catch {
        DispatchQueue.main.async {
          if self.requested == snapshot.values { self.requested = nil }
          self.onError?(error.localizedDescription)
        }
      }
    }
  }

  private func save<T: Encodable>(_ value: T, to target: URL) throws {
    let data = try JSONEncoder().encode(value)
    var template = Array(folder.appendingPathComponent(".scene.XXXXXX").path.utf8CString)
    let descriptor = mkstemp(&template)
    guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    let tmp = String(cString: template)
    defer { unlink(tmp) }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    try handle.write(contentsOf: data)
    try handle.close()
    guard rename(tmp, target.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
  }
}
