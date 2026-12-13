import CryptoKit
import Darwin
import Foundation

struct USBConfiguration: Decodable {
  let bundleIdentifier, remoteDirectory, reactionFilename: String
  let commandTimeoutSeconds: Int
  let clockToleranceSeconds: TimeInterval
  struct Scene: Decodable {
    let filename, consentFilename, widgetBundleIdentifier: String
    let maximumBytes: Int
    let repeatSeconds: TimeInterval
  }
  var scene: Scene? = nil
}

enum USBReceiver {
  // Xcode 27 uses properties.connection; prior versions expose connectionProperties.
  static func hasWiredPhone(in inventory: Data, udid: String) -> Bool {
    guard let root = try? JSONSerialization.jsonObject(with: inventory) as? [String: Any],
          let result = root["result"] as? [String: Any],
          let devices = result["devices"] as? [[String: Any]] else { return false }
    return devices.contains { device in
      let properties = device["properties"] as? [String: Any]
      let hardware = properties?["hardware"] as? [String: Any] ?? device["hardwareProperties"] as? [String: Any]
      let connection = properties?["connection"] as? [String: Any] ?? device["connectionProperties"] as? [String: Any]
      let state = connection?["state"] as? String ?? connection?["tunnelState"] as? String
      return (hardware?["udid"] as? String)?.caseInsensitiveCompare(udid) == .orderedSame
        && hardware?["deviceType"] as? String == "iPhone"
        && connection?["transportType"] as? String == "wired"
        && connection?["pairingState"] as? String == "paired"
        && state == "connected"
    }
  }

  static func runDeviceCommand(_ arguments: [String]) -> Bool {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    process.arguments = ["devicectl"] + arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return false }
    process.waitUntilExit()
    return process.terminationStatus == 0
  }

  private struct SceneConsent: Decodable { let device: String; let enabled: Bool }
  private struct Removal: Codable { let format: String; let updatedAt: Date; let revision: Int64? }
  private struct Delivery: Codable { let digest: Data; let date: Date }

  private static func privateBytes(_ url: URL, limit: Int) throws -> Data {
    let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? file.close() }
    var st = stat()
    guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
          st.st_uid == getuid(), st.st_mode & 0o777 == 0o600, st.st_size <= limit else {
      throw CocoaError(.fileReadNoPermission)
    }
    let data = try file.read(upToCount: limit + 1) ?? Data()
    guard data.count <= limit else { throw CocoaError(.fileReadTooLarge) }
    return data
  }

  private struct NearbyPair: Decodable { let device: String; let key: Data? }

  // Called only after the normal wired inventory and exclusive receiver lock succeeded.
  static func provisionNearby(device: String, directory: URL, temporary: URL, now: Date,
                              config: USBConfiguration, run: ([String]) -> Bool) {
    guard let scene = config.scene, scene.repeatSeconds > 0,
          scene.consentFilename == (scene.consentFilename as NSString).lastPathComponent else { return }
    func selectedKey() -> Data? {
      guard let bytes = try? privateBytes(directory.appendingPathComponent("StudyBuddy.nearby-pair.json"), limit: 4096),
            let pair = try? JSONDecoder().decode(NearbyPair.self, from: bytes), pair.device == device,
            let consentBytes = try? privateBytes(directory.appendingPathComponent(scene.consentFilename), limit: 4096),
            let consent = try? JSONDecoder().decode(SceneConsent.self, from: consentBytes), consent.device == device else { return nil }
      if !consent.enabled || pair.key == nil { return Data() }
      guard let key = pair.key, key.count == 32 else { return nil }
      return key
    }
    guard let key = selectedKey() else { return }
    let receipt = directory.appendingPathComponent(".nearby-delivery.json")
    let digest = Data(SHA256.hash(data: Data(device.utf8) + key))
    if let bytes = try? privateBytes(receipt, limit: 4096), let last = try? JSONDecoder().decode(Delivery.self, from: bytes),
       last.digest == digest, now >= last.date, now.timeIntervalSince(last.date) < scene.repeatSeconds { return }
    let stage = temporary.appendingPathComponent("nearby-bootstrap")
    defer { try? FileManager.default.removeItem(at: stage) }
    do {
      try key.write(to: stage, options: .atomic)
      guard chmod(stage.path, 0o600) == 0, selectedKey() == key,
            run(["device", "copy", "to", "--device", device, "--domain-type", "appDataContainer",
                 "--domain-identifier", config.bundleIdentifier, "--source", stage.path,
                 "--destination", "Library/Caches/StudyBuddy.nearby-key.v1", "--timeout", String(config.commandTimeoutSeconds)]),
            selectedKey() == key else { return }
      try JSONEncoder().encode(Delivery(digest: digest, date: now)).write(to: receipt, options: .atomic)
    } catch { return }
  }

  static func pushScene(device: String, directory: URL, temporary: URL, now: Date,
                        config: USBConfiguration, run: ([String]) -> Bool) {
    guard let scene = config.scene, scene.filename == (scene.filename as NSString).lastPathComponent,
          scene.consentFilename == (scene.consentFilename as NSString).lastPathComponent,
          scene.maximumBytes > 0, scene.maximumBytes < Int.max, scene.repeatSeconds > 0 else { return }
    let consentURL = directory.appendingPathComponent(scene.consentFilename)
    func consent() -> SceneConsent? {
      guard let bytes = try? privateBytes(consentURL, limit: scene.maximumBytes),
            let entry = try? JSONDecoder().decode(SceneConsent.self, from: bytes),
            entry.device.caseInsensitiveCompare(device) == .orderedSame else { return nil }
      return entry
    }
    guard let allowed = consent(),
          let bytes = try? privateBytes(directory.appendingPathComponent(scene.filename), limit: scene.maximumBytes) else { return }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let outgoing: Data
    if allowed.enabled {
      guard let pet = try? JSONDecoder().decode(CompanionSnapshot.self, from: bytes).checked(),
            pet.updatedAt <= now.addingTimeInterval(config.clockToleranceSeconds),
            let safe = try? encoder.encode(pet) else { return }
      outgoing = safe
    } else {
      guard let revoked = try? JSONDecoder().decode(Removal.self, from: bytes),
            revoked.format == "StudyBuddy.snapshot.unlinked.v1", let safe = try? encoder.encode(revoked) else { return }
      outgoing = safe
    }
    guard outgoing.count <= scene.maximumBytes else { return }
    let digest = Data(SHA256.hash(data: outgoing))
    let receipt = directory.appendingPathComponent(".scene-delivery.json")
    if let saved = try? privateBytes(receipt, limit: scene.maximumBytes),
       let last = try? JSONDecoder().decode(Delivery.self, from: saved), last.digest == digest,
       now >= last.date, now.timeIntervalSince(last.date) < scene.repeatSeconds { return }
    let stage = temporary.appendingPathComponent(scene.filename)
    do {
      try outgoing.write(to: stage, options: .atomic)
      for bundle in [scene.widgetBundleIdentifier, config.bundleIdentifier] {
        guard consent()?.enabled == allowed.enabled,
              run(["device", "copy", "to", "--device", device, "--domain-type", "appDataContainer",
                   "--domain-identifier", bundle, "--source", stage.path, "--destination", "Library/" + scene.filename,
                   "--timeout", String(config.commandTimeoutSeconds)]) else { return }
      }
      try encoder.encode(Delivery(digest: digest, date: now)).write(to: receipt, options: .atomic)
    } catch { return }
  }

  static func poll(device: String, destination: URL, config: USBConfiguration,
                   now: Date = Date(), run: ([String]) -> Bool = runDeviceCommand) throws {
    let fm = FileManager.default
    let directory = destination.deletingLastPathComponent()
    // Lock the directory itself so one-shot runs and launchd cannot race or leave a lock file.
    let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
    defer { close(fd) }
    var metadata = stat()
    guard fstat(fd, &metadata) == 0, metadata.st_uid == getuid(),
          metadata.st_mode & 0o777 == 0o700 else { throw CocoaError(.fileReadNoPermission) }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { return }

    let temporary = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: temporary) }
    let info = temporary.appendingPathComponent("devices.json")
    let timeout = ["--timeout", String(config.commandTimeoutSeconds)]
    guard run(["list", "devices", "--json-output", info.path] + timeout),
          let data = try? Data(contentsOf: info), hasWiredPhone(in: data, udid: device) else { return }

    provisionNearby(device: device, directory: directory, temporary: temporary, now: now, config: config, run: run)
    pushScene(device: device, directory: directory, temporary: temporary, now: now, config: config, run: run)
    let copy = temporary.appendingPathComponent(config.reactionFilename)
    guard run(["device", "copy", "from", "--device", device,
               "--domain-type", "appDataContainer", "--domain-identifier", config.bundleIdentifier,
               "--source", config.remoteDirectory + "/" + config.reactionFilename,
               "--destination", copy.path] + timeout),
          let incoming = try? PhoneReaction.read(copy),
          incoming.occurred.timeIntervalSinceReferenceDate > 0,
          incoming.occurred <= now.addingTimeInterval(config.clockToleranceSeconds) else { return }

    var existing = stat()
    if lstat(destination.path, &existing) == 0 {
      guard existing.st_mode & S_IFMT == S_IFREG, existing.st_uid == getuid(),
            existing.st_mode & 0o777 == 0o600 else {
        throw CocoaError(.fileWriteNoPermission)
      }
      let previous = try PhoneReaction.read(destination)
      guard previous.id != incoming.id, previous.occurred < incoming.occurred else { return }
    } else if errno != ENOENT {
      throw CocoaError(.fileReadUnknown)
    }
    // Keep the original phone timestamps even when the cable reconnects after an event expired.
    try Data(contentsOf: copy).write(to: destination, options: .atomic)
  }
}

#if !USB_RELAY_TESTING
@main struct USBRelayMain {
  static func main() {
    guard CommandLine.arguments.count == 4 else { exit(EX_USAGE) }
    umask(0o077)
    do {
      let settings = URL(fileURLWithPath: CommandLine.arguments[3])
      let config = try JSONDecoder().decode(USBConfiguration.self, from: Data(contentsOf: settings))
      let destination = URL(fileURLWithPath: CommandLine.arguments[2])
      guard destination.lastPathComponent == config.reactionFilename else { exit(EX_CONFIG) }
      try USBReceiver.poll(device: CommandLine.arguments[1], destination: destination, config: config)
    } catch {
      FileHandle.standardError.write(Data("StudyBuddy USB receiver could not read its settings or update its local file.\n".utf8))
      exit(EX_IOERR)
    }
  }
}
#endif
