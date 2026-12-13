import Darwin
import Foundation

@main struct Checks {
  static func main() throws {
    umask(0o077)
    let fm = FileManager.default
    let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: folder) }
    let destination = folder.appendingPathComponent("StudyBuddy.mood.json")
    let config = USBConfiguration(bundleIdentifier: "local.test.StudyBuddy",
                                  remoteDirectory: "Library/Application Support/StudyBuddy",
                                  reactionFilename: destination.lastPathComponent,
                                  commandTimeoutSeconds: 2, clockToleranceSeconds: 120)
    let selected = "fixture-phone"
    let now = Date()
    let first = PhoneReaction(at: now.addingTimeInterval(-1200), angrySeconds: 60, tiredSeconds: 60)
    let second = PhoneReaction(at: now, angrySeconds: 120, tiredSeconds: 60)
    let firstBytes = try JSONEncoder().encode(first)
    let secondBytes = try JSONEncoder().encode(second)
    var count = 0
    func check(_ value: Bool, _ name: String) {
      guard value else { fatalError(name) }
      count += 1
    }

    func inventory(udid: String = "fixture-phone", transport: String = "wired", pairing: String = "paired",
                   state: String = "connected", type: String = "iPhone", legacy: Bool = false) throws -> Data {
      let hardware = ["udid": udid, "deviceType": type]
      let connection = ["pairingState": pairing, "transportType": transport, legacy ? "tunnelState" : "state": state]
      let device: [String: Any] = legacy ? ["hardwareProperties": hardware, "connectionProperties": connection]
                                          : ["properties": ["hardware": hardware, "connection": connection]]
      return try JSONSerialization.data(withJSONObject: ["result": ["devices": [device]]])
    }
    let connected = try inventory()
    check(USBReceiver.hasWiredPhone(in: try inventory(udid: "FIXTURE-PHONE", legacy: true), udid: selected),
          "supports case-insensitive UDIDs and the older device schema")
    var commands = 0
    func poll(phone: Data, payload: Data?, listSucceeds: Bool = true, copySucceeds: Bool = true,
              duringCopy: (() -> Void)? = nil) throws {
      commands = 0
      try USBReceiver.poll(device: selected, destination: destination, config: config, now: now) { args in
        commands += 1
        if args.starts(with: ["list", "devices"]), let key = args.firstIndex(of: "--json-output") {
          try! phone.write(to: URL(fileURLWithPath: args[key + 1]))
          return listSucceeds
        }
        guard args.starts(with: ["device", "copy", "from", "--device", selected, "--domain-type", "appDataContainer",
                                 "--domain-identifier", config.bundleIdentifier, "--source",
                                 config.remoteDirectory + "/" + config.reactionFilename, "--destination"]),
              let key = args.firstIndex(of: "--destination") else { fatalError("unexpected device access") }
        duringCopy?()
        if let payload { try! payload.write(to: URL(fileURLWithPath: args[key + 1])) }
        return copySucceeds
      }
    }

    for other in [try inventory(transport: "localNetwork"), try inventory(pairing: "unpaired"),
                  try inventory(state: "disconnected"), try inventory(udid: "another-device"),
                  try inventory(type: "iPad"), Data("broken inventory".utf8)] {
      try poll(phone: other, payload: firstBytes)
      check(commands == 1 && !fm.fileExists(atPath: destination.path), "ignore unavailable or unselected devices")
    }
    try poll(phone: connected, payload: firstBytes, listSucceeds: false)
    check(commands == 1, "an unsuccessful device query cannot authorize copying")
    try poll(phone: connected, payload: nil, copySucceeds: false)
    check(!fm.fileExists(atPath: destination.path), "no substitute file if the phone has not exported yet")
    try poll(phone: connected, payload: firstBytes)
    let saved = try PhoneReaction.read(destination)
    check(saved == first && saved.face(at: now) == .calm, "backfill expired event without inventing a fresh reaction")
    let attrs = try fm.attributesOfItem(atPath: destination.path)
    check(attrs[.posixPermissions] as? NSNumber == 0o600, "snapshot is owner-only")

    try poll(phone: connected, payload: secondBytes, copySucceeds: false)
    check(try Data(contentsOf: destination) == firstBytes, "partial files from failed transfers stay unpublished")
    try poll(phone: connected, payload: secondBytes) {
      var nestedCommands = 0
      try! USBReceiver.poll(device: selected, destination: destination, config: config) { _ in
        nestedCommands += 1; return false
      }
      check(nestedCommands == 0, "concurrent runs do not overlap")
    }
    check(try Data(contentsOf: destination) == secondBytes, "publish newer authentic bytes unchanged")
    let stableAttributes = try fm.attributesOfItem(atPath: destination.path)
    var malformed = try JSONSerialization.jsonObject(with: secondBytes) as! [String: Any]
    malformed["ends"] = second.occurred.timeIntervalSinceReferenceDate - 100
    var duplicate = try JSONSerialization.jsonObject(with: secondBytes) as! [String: Any]
    duplicate["occurred"] = second.occurred.timeIntervalSinceReferenceDate + 1
    let future = PhoneReaction(at: now.addingTimeInterval(config.clockToleranceSeconds + 1), angrySeconds: 1, tiredSeconds: 1)
    let neutral = PhoneReaction(at: Date(timeIntervalSinceReferenceDate: 0), angrySeconds: 0, tiredSeconds: 0)
    let tie = PhoneReaction(at: now, angrySeconds: 5, tiredSeconds: 5)
    for bytes in [secondBytes, firstBytes, Data("bad".utf8), Data(repeating: 0x20, count: 4097),
                  try JSONSerialization.data(withJSONObject: malformed), try JSONSerialization.data(withJSONObject: duplicate),
                  try JSONEncoder().encode(future), try JSONEncoder().encode(neutral), try JSONEncoder().encode(tie)] {
      try poll(phone: connected, payload: bytes)
      let attrs = try fm.attributesOfItem(atPath: destination.path)
      check(try Data(contentsOf: destination) == secondBytes
              && attrs[.systemFileNumber] as? NSNumber == stableAttributes[.systemFileNumber] as? NSNumber,
            "stale, duplicate and malformed events do not replace the valid file")
    }
    try fm.removeItem(at: destination)
    let unrelated = folder.appendingPathComponent("unrelated.txt")
    let original = Data("unrelated data".utf8)
    try original.write(to: unrelated)
    try fm.createSymbolicLink(at: destination, withDestinationURL: unrelated)
    do {
      try poll(phone: connected, payload: secondBytes)
      fatalError("symlink destination was accepted")
    } catch { check(try Data(contentsOf: unrelated) == original, "refuse to write through a symlink") }
    let consent = folder.appendingPathComponent("consent.json")
    let sceneFile = folder.appendingPathComponent("scene.json")
    let staging = folder.appendingPathComponent("staging", isDirectory: true)
    try fm.createDirectory(at: staging, withIntermediateDirectories: false)
    var sceneConfig = config
    sceneConfig.scene = .init(filename: sceneFile.lastPathComponent, consentFilename: consent.lastPathComponent,
                             widgetBundleIdentifier: "local.test.StudyBuddy.widget", maximumBytes: 65536, repeatSeconds: 300)
    var actual = CompanionSnapshot(format: CompanionSnapshot.identifier, updatedAt: now,
                                   values: .init(stage: 2, sets: 3, harvest: 1, food: 44, mood: 57))
    actual.revision = 172
    let started = now.addingTimeInterval(-34)
    var baked = CompanionSnapshot.Scene.Frame(startsAt: started, endsAt: now, action: .hobby, sprite: "idle")
    baked.hobby = .baking
    baked.hobbyStartedAt = started
    baked.hobbyDuration = 34
    baked.hobbyItem = "🥐"
    actual.values.lastBake = CompanionSnapshot.BakeMemory.completed(title: "Pastry fixture", observed: baked,
        at: now, stage: 2, thinness: 0.2, sick: false)
    check(actual.values.lastBake != nil, "fixture has a verified completed bake")
    var withUnrelated = try JSONSerialization.jsonObject(with: JSONEncoder().encode(actual)) as! [String: Any]
    withUnrelated["unrelated"] = "fixture"
    try JSONSerialization.data(withJSONObject: withUnrelated).write(to: sceneFile)
    func authorization(_ enabled: Bool, for device: String = "fixture-phone") throws {
      try JSONSerialization.data(withJSONObject: ["enabled": enabled, "device": device]).write(to: consent, options: .atomic)
    }
    var submitted: [(String, Data)] = []
    func send(at time: Date = now, succeeds: Bool = true) {
      submitted.removeAll()
      USBReceiver.pushScene(device: selected, directory: folder, temporary: staging, now: time, config: sceneConfig) { args in
        guard args.starts(with: ["device", "copy", "to", "--device", selected]),
              let id = args.firstIndex(of: "--domain-identifier"), let source = args.firstIndex(of: "--source"),
              let dest = args.firstIndex(of: "--destination"), args[dest + 1] == "Library/scene.json" else { fatalError("unexpected outbound path") }
        submitted.append((args[id + 1], try! Data(contentsOf: URL(fileURLWithPath: args[source + 1]))))
        return succeeds
      }
    }
    send(); check(submitted.isEmpty, "no forward transfer without a separate device consent")
    try authorization(true, for: "second-phone")
    send(); check(submitted.isEmpty, "consent for a different phone cannot authorize transfer")
    try authorization(true)
    send(succeeds: false); check(submitted.count == 1, "failed copy is retried on next run")
    send()
    check(submitted.map(\.0) == ["local.test.StudyBuddy.widget", "local.test.StudyBuddy"], "deliver to widget and phone containers")
    let sentSnapshot = try JSONDecoder().decode(CompanionSnapshot.self, from: submitted[0].1).checked()
    check(sentSnapshot == actual && !String(decoding: submitted[0].1, as: UTF8.self).contains("unrelated"), "only verified snapshot fields are transmitted")
    send(); check(submitted.isEmpty, "poll skips a previously acknowledged unchanged snapshot")
    send(at: now.addingTimeInterval(301)); check(submitted.count == 2, "bounded redelivery restores a reinstalled container")
    try authorization(false)
    send(); check(submitted.isEmpty, "revocation cannot send old pet data")
    try JSONSerialization.data(withJSONObject: ["format":"StudyBuddy.snapshot.unlinked.v1",
               "updatedAt":now.timeIntervalSinceReferenceDate, "revision":173, "unrelated":"fixture"]).write(to: sceneFile)
    send()
    check(submitted.count == 2 && !String(decoding: submitted[0].1, as: UTF8.self).contains("unrelated"), "revocation delivers only a typed tombstone")
    let record = try JSONSerialization.jsonObject(with: submitted[0].1) as! [String: Any]
    check(record["revision"] as? Int == 173, "USB preserves the ordered revocation")
    print("USB receiver: \(count) checks passed.")
  }
}
