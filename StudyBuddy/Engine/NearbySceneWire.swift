import CryptoKit
import Foundation

/// Versioned GATT identifiers. Bidirectional proofs bind both nonces before either endpoint uses the session.
enum NearbySceneWire {
  static let serviceUUID = "88B76358-BB2F-4FC5-89AC-51A91FC03020"
  static let challengeUUID = "88B76358-BB2F-4FC5-89AC-51A91FC03021"
  static let proofUUID = "88B76358-BB2F-4FC5-89AC-51A91FC03022"
  static let snapshotUUID = "88B76358-BB2F-4FC5-89AC-51A91FC03023"

  private static let context = Data("StudyBuddy.nearby.snapshot.v2".utf8)
  private static let macContext = Data("StudyBuddy.nearby.mac-proof.v2".utf8)
  private static let phoneContext = Data("StudyBuddy.nearby.phone-proof.v2".utf8)
  private static let trafficContext = Data("StudyBuddy.nearby.mac-to-phone.v2".utf8)
  static let handshakeWriteBytes = 33
  static let challengeBytes = 64
  static let maximumBytes = 262_144
  // First four bytes are a random transfer identifier; the next four are a big-endian offset.
  // The final byte marks the end of the transfer.
  private static let header = 9
  enum Failure: Error { case invalid }

  static func randomKey() -> Data {
    SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
  }

  struct Session { fileprivate let trafficKey: SymmetricKey }

  static func phoneHello() -> Data { Data([1]) + randomKey() }

  static func isHello(_ message: Data) -> Bool {
    message.count == handshakeWriteBytes && message.first == 1
  }

  static func macChallenge(hello: Data, key: Data) throws -> Data {
    guard isHello(hello), key.count == 32 else { throw Failure.invalid }
    let nonce = randomKey()
    let tag = HMAC<SHA256>.authenticationCode(for: macContext + hello + nonce, using: SymmetricKey(data: key))
    return nonce + Data(tag)
  }

  private static func session(from key: SymmetricKey, transcript: Data) -> Session {
    Session(trafficKey: HKDF<SHA256>.deriveKey(inputKeyMaterial: key, salt: transcript,
                                               info: trafficContext, outputByteCount: 32))
  }

  static func phoneAnswer(hello: Data, challenge: Data, key: Data) throws -> (proof: Data, session: Session) {
    guard isHello(hello), challenge.count == challengeBytes, key.count == 32 else { throw Failure.invalid }
    let root = SymmetricKey(data: key)
    let transcript = hello + challenge.prefix(32)
    guard HMAC<SHA256>.isValidAuthenticationCode(challenge.suffix(32), authenticating: macContext + transcript,
                                                 using: root) else { throw Failure.invalid }
    let proof = HMAC<SHA256>.authenticationCode(for: phoneContext + transcript, using: root)
    return (Data([2]) + Data(proof), session(from: root, transcript: transcript))
  }

  static func macSession(hello: Data, challenge: Data, proof: Data, key: Data) throws -> Session {
    guard isHello(hello), challenge.count == challengeBytes, key.count == 32,
          proof.count == handshakeWriteBytes, proof.first == 2 else { throw Failure.invalid }
    let root = SymmetricKey(data: key)
    let transcript = hello + challenge.prefix(32)
    guard HMAC<SHA256>.isValidAuthenticationCode(proof.dropFirst(), authenticating: phoneContext + transcript,
                                                 using: root) else { throw Failure.invalid }
    return session(from: root, transcript: transcript)
  }

  static func seal(_ snapshot: CompanionSnapshot, session: Session) throws -> Data {
    let bytes = try JSONEncoder().encode(snapshot.checked())
    guard bytes.count <= maximumBytes - 28 else { throw Failure.invalid }
    guard let sealed = try AES.GCM.seal(bytes, using: session.trafficKey, authenticating: context).combined else { throw Failure.invalid }
    return sealed
  }

  struct Transfer {
    private let encrypted: Data
    private let id = UInt32.random(in: .min ... .max)
    private(set) var offset = 0

    init(_ encrypted: Data) { self.encrypted = encrypted }

    func next(mtu: Int) -> Data? {
      guard offset < encrypted.count, mtu > header else { return nil }
      let end = min(encrypted.count, offset + min(mtu, 512) - header)
      var token = id.bigEndian
      var position = UInt32(offset).bigEndian
      var packet = withUnsafeBytes(of: &token) { Data($0) }
      withUnsafeBytes(of: &position) { packet.append(contentsOf: $0) }
      packet.append(end == encrypted.count ? 1 : 0)
      packet.append(encrypted[offset..<end])
      return packet
    }

    mutating func didSend(_ packet: Data) { offset += packet.count - header }
  }

  struct Assembler {
    private var id: Data?
    private var buffered = Data()
    mutating func receive(_ packet: Data, session: Session) throws -> CompanionSnapshot? {
      do {
        guard packet.count > header, packet.count <= 512 else { throw Failure.invalid }
        let token = Data(packet.prefix(4))
        let offset = packet.dropFirst(4).prefix(4).reduce(0) { $0 << 8 | Int($1) }
        let final = packet[packet.startIndex + 8]
        if offset == 0 { id = token; buffered = Data() }
        guard id == token, buffered.count == offset, final <= 1,
              buffered.count + packet.count - header <= maximumBytes else { throw Failure.invalid }
        buffered.append(contentsOf: packet.dropFirst(header))
        guard final == 1 else { return nil }
        let box = try AES.GCM.SealedBox(combined: buffered)
        let bytes = try AES.GCM.open(box, using: session.trafficKey, authenticating: context)
        let snapshot = try JSONDecoder().decode(CompanionSnapshot.self, from: bytes).checked()
        self = Self()
        return snapshot
      } catch {
        self = Self()
        throw error
      }
    }
  }
}
