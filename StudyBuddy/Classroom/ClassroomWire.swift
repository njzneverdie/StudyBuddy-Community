import CryptoKit
import Foundation

struct ClassroomRules: Decodable {
  let alphabet, serviceType, path, tunnelDomain: String
  let maxGoalLength, maximumGoalLifetimeSeconds: Int
  let furOptions, outfitOptions: [String]
  let directoryURL: URL
  let directoryLeaseSeconds, directoryRenewSeconds, directoryRequestSeconds, tunnelRetrySeconds, tunnelMaxRetrySeconds, tunnelGraceSeconds: Int
  let codeLength, maxSeats, maxNameLength, heartbeatSeconds, awayAfterSeconds, maxBodyBytes, tunnelStartupSeconds: Int

  let messageLength, bubbleSeconds, pairingSeconds, pairingLength, messageIntervalSeconds, displayRefreshSeconds: Int

  // Public builds ship without a directory. Only an explicit HTTPS origin enables hosting.
  var hasDirectory: Bool {
    guard let host = directoryURL.host?.lowercased(), !host.isEmpty,
          host != "invalid", !host.hasSuffix(".invalid"), !host.hasSuffix("."),
          directoryURL.scheme == "https", directoryURL.user == nil, directoryURL.password == nil,
          directoryURL.port == nil, directoryURL.query == nil, directoryURL.fragment == nil,
          directoryURL.absoluteString == "https://" + host else { return false }
    return true
  }

  static let shared: Self = {
    guard let url = Bundle.main.url(forResource: "classroom", withExtension: "json"),
          let data = try? Data(contentsOf: url),
          let rules = try? JSONDecoder().decode(Self.self, from: data),
          rules.codeLength > 0, Set(rules.alphabet).count > 1, rules.maxSeats > 0,
          rules.maxGoalLength > 0, rules.maximumGoalLifetimeSeconds > 0, !rules.furOptions.isEmpty, !rules.outfitOptions.isEmpty,
          rules.maxNameLength > 0, rules.heartbeatSeconds > 0, rules.awayAfterSeconds > rules.heartbeatSeconds,
          rules.maxBodyBytes > 0, rules.tunnelStartupSeconds > 0, rules.tunnelGraceSeconds > 0,
          rules.directoryRenewSeconds > 0, rules.directoryLeaseSeconds > rules.directoryRenewSeconds,
          rules.directoryRequestSeconds > 0, rules.tunnelRetrySeconds > 0,
          rules.tunnelMaxRetrySeconds >= rules.tunnelRetrySeconds, rules.messageLength > 0,
          rules.bubbleSeconds > 0, rules.pairingSeconds > 0, rules.pairingLength > 0,
          rules.messageIntervalSeconds > 0, rules.displayRefreshSeconds > 0 else {
      preconditionFailure("The classroom configuration is missing or invalid.")
    }
    return rules
  }()
}

enum ClassroomCode {
  static func make() -> String {
    let rules = ClassroomRules.shared
    var rng = SystemRandomNumberGenerator()
    return String((0..<rules.codeLength).map { _ in rules.alphabet.randomElement(using: &rng)! })
  }

  static func roomCode(for secret: String) -> String {
    let rules = ClassroomRules.shared, alphabet = Array(rules.alphabet)
    let digest = SHA256.hash(data: Data(("StudyBuddy.room.v1/" + secret).utf8))
    return String(digest.prefix(rules.codeLength).map { alphabet[Int($0) % alphabet.count] })
  }

  static func hostSecret() -> String {
    var rng = SystemRandomNumberGenerator()
    return (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &rng)) }.joined()
  }

  static func normalized(_ raw: String) -> String? {
    let rules = ClassroomRules.shared
    let code = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      .filter { $0 != " " && $0 != "-" }.uppercased()
    guard code.count == rules.codeLength, code.allSatisfy({ rules.alphabet.contains($0) }) else { return nil }
    return code
  }

  // Only the derived discovery name is visible in local-network advertisements.
  static func discoveryName(_ code: String) -> String {
    let digest = SHA256.hash(data: Data(("StudyBuddy.classroom.v1/" + code).utf8))
    return "sb-" + digest.prefix(12).map { String(format: "%02x", $0) }.joined()
  }
}

struct ClassroomAddress: Codable, Equatable {
  let code: String
  let remoteURL: URL?

  var isReachableByConfiguration: Bool {
    if let remoteURL { return Self.invitation(code: code, origin: remoteURL) != nil }
    return ClassroomRules.shared.hasDirectory
  }

  init?(input: String) {
    let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
    if let local = ClassroomCode.normalized(value) {
      code = local
      remoteURL = nil
      return
    }
    if let link = URLComponents(string: value), link.scheme?.lowercased() == "https",
       link.user == nil, link.password == nil, link.port == nil, link.query == nil,
       link.path.isEmpty || link.path == "/", let host = link.host?.lowercased(),
       let code = link.fragment.flatMap(ClassroomCode.normalized) {
      if host == ClassroomRules.shared.directoryURL.host {
        self.code = code
        remoteURL = nil
        return
      }
      let suffix = "." + ClassroomRules.shared.tunnelDomain
      guard host.hasSuffix(suffix), let origin = Self.origin(for: String(host.dropLast(suffix.count))) else { return nil }
      self.code = code
      remoteURL = origin
      return
    }
    let parts = value.components(separatedBy: "/")
    guard parts.count == 2, let code = ClassroomCode.normalized(parts[1]),
          let origin = Self.origin(for: parts[0].lowercased()) else { return nil }
    self.code = code
    remoteURL = origin
  }

  private static func origin(for slug: String) -> URL? {
    guard (1...63).contains(slug.utf8.count), slug.first != "-", slug.last != "-",
          slug.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }) else { return nil }
    return URL(string: "https://" + slug + "." + ClassroomRules.shared.tunnelDomain)
  }

  static func invitation(code: String, origin: URL) -> String? {
    let suffix = "." + ClassroomRules.shared.tunnelDomain
    guard let raw = origin.host?.lowercased(), raw.hasSuffix(suffix), let normalized = ClassroomCode.normalized(code) else { return nil }
    let slug = String(raw.dropLast(suffix.count))
    guard let canonical = Self.origin(for: slug), origin == canonical else { return nil }
    return slug + "/" + normalized
  }
}

struct ClassroomLook: Codable, Equatable, Hashable {
  var fur: String = "cream"
  var outfit: String = "natural"
}

struct ClassroomStudyGoal: Codable, Equatable, Hashable {
  var text: String
  var done: Bool
  var expiresAt: Date
}

struct ClassroomProfile: Codable, Equatable, Hashable {
  var look: ClassroomLook = .init()
  var goal: ClassroomStudyGoal? = nil

  func visible(at date: Date) -> Self {
    guard let goal, goal.expiresAt <= date else { return self }
    return Self(look: look)
  }
}

struct ClassroomSeat: Identifiable, Codable, Equatable {
  let id: UUID
  var name: String
  var isAway: Bool
  var bubble: ClassroomBubble? = nil
  var profile: ClassroomProfile? = nil
}

struct ClassroomBubble: Codable, Equatable, Identifiable {
  let id: UUID
  let text: String
  let expiresAt: Date
}

enum ClassroomAction: String, Codable { case join, poll, away, back, leave, watch, pairing, claimSpeaker, say, profile, studyPulse }

// Local HTTP metadata. The Mac host receives only the Codable classroom request.
struct ClassroomWidgetEnrollment: Equatable {
  let token: String
  let version: Int
  var headerToken: String { token.isEmpty ? "clear" : token }
}

struct ClassroomRequest: Codable {
  let code: String
  let memberID: UUID
  let credential: String
  let name: String?
  let action: ClassroomAction
  let sequence: Int
  var text: String? = nil
  var pairingCode: String? = nil
  var profile: ClassroomProfile? = nil
}

struct ClassroomResponse: Codable {
  let seats: [ClassroomSeat]
  let error: String?
  var pairingCode: String? = nil
  var pairingExpiresAt: Date? = nil
  var serverTime: Date? = nil
  var membershipSequence: Int? = nil

  func withLocalDeadlines(receivedAt: Date = Date()) -> Self {
    guard let serverTime else { return self }
    func dateOnThisDevice(_ date: Date) -> Date {
      receivedAt.addingTimeInterval(date.timeIntervalSince(serverTime))
    }
    let localSeats = seats.map { seat in
      var seat = seat
      if let bubble = seat.bubble {
        seat.bubble = ClassroomBubble(id: bubble.id, text: bubble.text, expiresAt: dateOnThisDevice(bubble.expiresAt))
      }
      return seat
    }
    return Self(seats: localSeats, error: error, pairingCode: pairingCode,
                pairingExpiresAt: pairingExpiresAt.map(dateOnThisDevice), membershipSequence: membershipSequence)
  }
}
