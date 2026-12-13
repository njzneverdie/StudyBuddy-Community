import CryptoKit
import Foundation

/// Per-seat state: a paired Mac can speak for this seat, but it cannot move or remove its owner.
struct ClassroomVoice {
  enum Issue: String, Error {
    case invalidRequest, invalidPairing, unauthorized, away, stale, tooFast

    var status: Int {
      switch self {
      case .invalidRequest: return 400
      case .invalidPairing, .unauthorized: return 403
      case .away, .stale: return 409
      case .tooFast: return 429
      }
    }
  }

  struct PIN {
    let value: String
    let validUntil: TimeInterval
    let expiresAt: Date
    var guesses: [TimeInterval] = []
  }

  struct Snapshot: Codable, Equatable {
    fileprivate let speaker: Data?
    fileprivate let claimReceipt: Data?
    fileprivate let phoneSpeech: Speech?
    fileprivate let macSpeech: Speech?

    var isValid: Bool {
      if (speaker == nil) != (claimReceipt == nil) || (speaker == nil && macSpeech != nil) { return false }
      return [speaker, claimReceipt].compactMap { $0 }.allSatisfy { $0.count == SHA256.byteCount }
        && [phoneSpeech, macSpeech].compactMap { $0 }.allSatisfy { $0.sequence >= 0 && $0.digest.count == SHA256.byteCount }
    }
  }

  fileprivate struct Speech: Codable, Equatable {
    let sequence: Int
    let digest: Data
  }

  private(set) var pin: PIN?
  private var claimReceipt: Data?
  private var speaker: Data?
  private var phoneSpeech: Speech?
  private var macSpeech: Speech?
  private var lastSpeechAt: TimeInterval?
  private(set) var bubble: ClassroomBubble?
  private(set) var bubbleUntil: TimeInterval?

  init() {}

  init(restoring snapshot: Snapshot) {
    speaker = snapshot.speaker
    claimReceipt = snapshot.claimReceipt
    phoneSpeech = snapshot.phoneSpeech
    macSpeech = snapshot.macSpeech
  }

  var snapshot: Snapshot {
    Snapshot(speaker: speaker, claimReceipt: claimReceipt, phoneSpeech: phoneSpeech, macSpeech: macSpeech)
  }

  static func digest(_ text: String) -> Data {
    Data(SHA256.hash(data: Data(text.utf8)))
  }

  // Only the already-paired speaker can retry a claim whose successful reply was lost.
  private static func receipt(speaker: Data, pin: String) -> Data {
    Data(SHA256.hash(data: speaker + Data(pin.utf8)))
  }

  private func previouslyClaimed(_ code: String) -> Bool {
    guard let speaker else { return false }
    return Self.receipt(speaker: speaker, pin: code) == claimReceipt
  }

  mutating func offerPIN(now: TimeInterval, rules: ClassroomRules, excluding used: Set<String>) -> PIN {
    if let pin, now < pin.validUntil { return pin }
    let duration = Double(rules.pairingSeconds)
    // Prefixing zeros is intentional: a six-digit PIN is always six characters long.
    var candidate: String
    repeat {
      candidate = String((0..<rules.pairingLength).map { _ in Character(String(Int.random(in: 0...9))) })
    } while used.contains(candidate) || previouslyClaimed(candidate)
    let newPIN = PIN(value: candidate, validUntil: now + duration, expiresAt: Date().addingTimeInterval(duration))
    pin = newPIN
    return newPIN
  }

  func isPairedMac(_ token: Data) -> Bool {
    token == speaker
  }

  mutating func claim(_ request: ClassroomRequest, owner: Data, credential: Data, now: TimeInterval, rules: ClassroomRules) throws {
    guard let code = request.pairingCode?.trimmingCharacters(in: .whitespaces),
          code.utf8.count == rules.pairingLength, code.utf8.allSatisfy({ (48...57).contains($0) }),
          credential != owner else { throw Issue.invalidPairing }
    if credential == speaker, previouslyClaimed(code) { return }
    guard var issued = pin, now < issued.validUntil else { throw Issue.invalidPairing }
    // Guess throttling belongs to this PIN/seat; other members can always pair independently.
    let window = min(Double(rules.pairingSeconds), 30)
    issued.guesses.removeAll { now - $0 >= window }
    guard issued.guesses.count < 5 else { throw Issue.tooFast }
    guard code == issued.value else {
      issued.guesses.append(now)
      pin = issued
      throw Issue.invalidPairing
    }
    speaker = credential
    claimReceipt = Self.receipt(speaker: credential, pin: code)
    macSpeech = nil
    pin = nil
  }

  mutating func say(_ request: ClassroomRequest, owner: Data, credential: Data, away: Bool, now: TimeInterval, rules: ClassroomRules) throws {
    let isOwner = credential == owner
    guard isOwner || credential == speaker else { throw Issue.unauthorized }
    guard let raw = request.text, !raw.unicodeScalars.contains(where: Self.disallowed) else { throw Issue.invalidRequest }
    let text = raw.trimmingCharacters(in: .whitespaces)
    guard !text.isEmpty, text.count <= rules.messageLength, text.utf8.count <= rules.messageLength * 8 else {
      throw Issue.invalidRequest
    }
    let digest = Self.digest(text.precomposedStringWithCanonicalMapping)
    if let latest = isOwner ? phoneSpeech : macSpeech {
      if latest.sequence == request.sequence && latest.digest == digest { return }
      guard request.sequence > latest.sequence else { throw Issue.stale }
    }
    guard !away else { throw Issue.away }
    if let lastSpeechAt, now - lastSpeechAt < Double(rules.messageIntervalSeconds) { throw Issue.tooFast }
    let speech = Speech(sequence: request.sequence, digest: digest)
    if isOwner { phoneSpeech = speech } else { macSpeech = speech }
    lastSpeechAt = now
    let duration = Double(rules.bubbleSeconds)
    bubble = ClassroomBubble(id: UUID(), text: text, expiresAt: Date().addingTimeInterval(duration))
    bubbleUntil = now + duration
  }

  mutating func hideBubble() {
    bubble = nil
    bubbleUntil = nil
  }

  private static func disallowed(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.properties.generalCategory {
    case .control, .lineSeparator, .paragraphSeparator:
      return true
    case .format:
      // The joiner is essential for ordinary emoji such as a family or a person at a desk.
      return scalar.value != 0x200D && scalar.value != 0x200C
    default: return false
    }
  }
}
