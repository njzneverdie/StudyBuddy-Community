import Foundation
import Darwin

@main struct Checks {
  static func packets(_ data: Data, mtu: Int) -> [Data] {
    var transfer = NearbySceneWire.Transfer(data)
    var chunks: [Data] = []
    while let p = transfer.next(mtu: mtu) {
      precondition(p == transfer.next(mtu: mtu), "blocked sends must retain their offset")
      chunks.append(p)
      transfer.didSend(p)
    }
    return chunks
  }

  static func receive(_ packets: [Data], _ session: NearbySceneWire.Session) throws -> CompanionSnapshot? {
    var result: CompanionSnapshot?, receiver = NearbySceneWire.Assembler()
    for p in packets { result = try receiver.receive(p, session: session) }
    return result
  }

  static func main() throws {
    umask(0o077)
    var count = 0
    func check(_ value: Bool, _ why: String) { precondition(value, why); count += 1 }
    let key = NearbySceneWire.randomKey(), wrong = NearbySceneWire.randomKey()
    let hello = NearbySceneWire.phoneHello(), newHello = NearbySceneWire.phoneHello()
    let challenge = try NearbySceneWire.macChallenge(hello: hello, key: key)
    let nextChallenge = try NearbySceneWire.macChallenge(hello: newHello, key: key)
    let answer = try NearbySceneWire.phoneAnswer(hello: hello, challenge: challenge, key: key)
    let freshAnswer = try NearbySceneWire.phoneAnswer(hello: newHello, challenge: nextChallenge, key: key)
    let sender = try NearbySceneWire.macSession(hello: hello, challenge: challenge, proof: answer.proof, key: key)
    let newSender = try NearbySceneWire.macSession(hello: newHello, challenge: nextChallenge, proof: freshAnswer.proof, key: key)
    check((try? NearbySceneWire.phoneAnswer(hello: newHello, challenge: challenge, key: key)) == nil, "phone requires Mac proof for this phone nonce")
    check((try? NearbySceneWire.phoneAnswer(hello: hello, challenge: challenge, key: wrong)) == nil, "another Mac key fails mutual authentication")
    check((try? NearbySceneWire.macSession(hello: newHello, challenge: nextChallenge, proof: answer.proof, key: key)) == nil, "stale phone proof fails")
    check((try? NearbySceneWire.macSession(hello: hello, challenge: challenge, proof: Data([2]) + challenge.suffix(32), key: key)) == nil,
          "direction-specific proofs cannot be interchanged")
    let otherChallenge = try NearbySceneWire.macChallenge(hello: hello, key: key)
    check((try? NearbySceneWire.macSession(hello: hello, challenge: otherChallenge, proof: answer.proof, key: key)) == nil, "phone proof binds fresh Mac nonce too")
    var changed = challenge; changed[changed.count - 1] ^= 1
    check((try? NearbySceneWire.phoneAnswer(hello: hello, challenge: changed, key: key)) == nil, "modified Mac proof rejected")
    let now = Date()
    let s = CompanionSnapshot(format: CompanionSnapshot.identifier, updatedAt: now,
                              values: .init(stage: 2, sets: 5, harvest: 4, food: 46, mood: 72))
    let cipher = try NearbySceneWire.seal(s, session: sender)
    check(cipher != (try NearbySceneWire.seal(s, session: sender)), "fresh nonces")
    for mtu in [20, 35, 185, 512] {
      let frames = packets(cipher, mtu: mtu)
      check(frames.allSatisfy({$0.count <= mtu}), "respect negotiated MTU")
      check(try receive(frames, answer.session) == s, "restore all verified fields")
    }
    let frames = packets(cipher, mtu: 20)
    var modified = frames
    modified[modified.count - 1][modified.last!.count - 1] ^= 1
    check((try? receive(modified, answer.session)) == nil, "reject modified ciphertext")
    check((try? receive(Array(frames.dropFirst()), answer.session)) == nil, "reject incomplete transfer")
    check((try? receive(frames, freshAnswer.session)) == nil, "previous connection ciphertext rejected on the new session")
    check(try receive([frames[0]] + packets(cipher, mtu: 35), answer.session) == s, "newest complete transfer supersedes partial")
    let currentFrames = packets(try NearbySceneWire.seal(s, session: newSender), mtu: 20)
    check(try receive(currentFrames, freshAnswer.session) == s, "latest unchanged scene can be encrypted again on legitimate reconnect")
    check((try? receive(currentFrames, answer.session)) == nil, "new session is independent from previous session")
    var bad = s; bad.values.stage = 99
    check((try? NearbySceneWire.seal(bad, session: sender)) == nil, "only checked snapshots may be sent")
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: dir) }
    let usb = USBSceneShare(folder: dir, device: "paired-fixture")
    check((try? NearbyScenePairing.setEnabled(true, for: usb)) == nil, "USB scene consent is required")
    try usb.setEnabled(true)
    check(NearbyScenePairing.key(for: usb) == nil, "USB consent alone does not opt in to Bluetooth")
    try NearbyScenePairing.setEnabled(true, for: usb)
    let pair = NearbyScenePairing.key(for: usb)!
    try NearbyScenePairing.setEnabled(true, for: usb)
    check(pair.count == 32 && NearbyScenePairing.key(for: usb) == pair, "idempotent enable preserves this pairing")
    check(NearbyScenePairing.key(for: USBSceneShare(folder: dir, device: "other")) == nil, "other device scoped out")
    let url = dir.appendingPathComponent(NearbyScenePairing.filename)
    check((try fm.attributesOfItem(atPath: url.path))[.posixPermissions] as? Int == 0o600, "private Mac key")
    let staging = dir.appendingPathComponent("staging")
    try fm.createDirectory(at: staging, withIntermediateDirectories: false)
    var config = USBConfiguration(bundleIdentifier: "test.StudyBuddy", remoteDirectory: "unused",
                                  reactionFilename: "unused", commandTimeoutSeconds: 2, clockToleranceSeconds: 120)
    config.scene = .init(filename: "scene", consentFilename: usb.authorization.lastPathComponent, widgetBundleIdentifier: "test.widget", maximumBytes: 4096, repeatSeconds: 300)
    func delivery(device: String = "paired-fixture", success: Bool = true, at date: Date = now) -> [Data] {
      var delivered: [Data] = []
      USBReceiver.provisionNearby(device: device, directory: dir, temporary: staging, now: date, config: config) { args in
        precondition(args[args.firstIndex(of: "--domain-identifier")! + 1] == config.bundleIdentifier)
        precondition(args[args.firstIndex(of: "--destination")! + 1] == "Library/Caches/StudyBuddy.nearby-key.v1")
        let src = URL(fileURLWithPath: args[args.firstIndex(of: "--source")! + 1])
        delivered.append(try! Data(contentsOf: src)); return success
      }
      return delivered
    }
    check(delivery(device: "other").isEmpty, "never provision another wired handset")
    check(delivery(success: false) == [pair] && delivery() == [pair], "failed provisioning retried")
    check(delivery().isEmpty && delivery(at: now.addingTimeInterval(310)) == [pair], "dedup and restore cleared cache")
    try NearbyScenePairing.setEnabled(false, for: usb)
    check(NearbyScenePairing.key(for: usb) == nil && delivery() == [Data()], "revoke only by empty bytes")
    try NearbyScenePairing.setEnabled(true, for: usb)
    check(NearbyScenePairing.key(for: usb) != pair, "new consent rotates the old key")
    try usb.setEnabled(false)
    check(NearbyScenePairing.key(for: usb) == nil, "withdrawn USB permission stops BLE")
    check(try fm.contentsOfDirectory(atPath: staging.path).isEmpty, "secret copies removed after every attempt")
    print("Nearby scene transport: \(count) checks passed.")
  }
}
