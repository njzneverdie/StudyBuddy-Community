import Foundation

extension Checks {
  static func checkRosterRecovery() throws {
    let code = ClassroomCode.make()
    var roster = ClassroomRoster(code: code)
    let a = UUID(), b = UUID(), departed = UUID()
    let owner = UUID().uuidString, mac = UUID().uuidString, guest = UUID().uuidString
    let other = UUID().uuidString
    let privateMessage = "A message that must disappear when the room restarts"
    let look = ClassroomLook(fur: ClassroomRules.shared.furOptions.last!, outfit: ClassroomRules.shared.outfitOptions.last!)
    let profile = ClassroomProfile(look: look)

    func act(_ action: ClassroomAction, _ id: UUID, _ credential: String, _ seq: Int, at: Double,
             pin: String? = nil, text: String? = nil, profile: ClassroomProfile? = nil) -> ClassroomResponse {
      roster.apply(.init(code: code, memberID: id, credential: credential, name: id == a ? "Alice" : "Ben",
                         action: action, sequence: seq, text: text, pairingCode: pin, profile: profile), at: at).1
    }

    try check(act(.join, a, owner, 4, at: 100).error == nil, "first seat")
    try check(act(.join, b, guest, 1, at: 100).error == nil, "second seat")
    try check(act(.profile, a, owner, 5, at: 100, profile: profile).error == nil, "customize seat")
    try check(act(.away, b, guest, 2, at: 100).error == nil, "explicit temporary leave")
    try check(act(.leave, departed, other, 11, at: 100).error == nil, "early departure")
    guard let pin = act(.pairing, a, owner, 0, at: 100).pairingCode,
          let pending = act(.pairing, b, guest, 0, at: 100).pairingCode else {
      throw Failure(description: "issue distinct pairing PINs")
    }
    try check(act(.claimSpeaker, a, mac, 0, at: 100, pin: pin).error == nil, "pair a Mac")
    try check(act(.say, a, mac, 8, at: 100, text: privateMessage).error == nil, "Mac sends message")
    let next = 100 + Double(ClassroomRules.shared.messageIntervalSeconds)
    try check(act(.say, a, owner, 6, at: next, text: "café").error == nil, "owner sends message")

    let saved = roster.snapshot
    for action: ClassroomAction in [.poll, .watch, .pairing, .studyPulse] {
      let response = act(action, a, action == .studyPulse ? mac : owner, 0, at: next)
      try check(response.error == nil && roster.snapshot == saved && !ClassroomRoster.mayChangeSnapshot(action),
                "routine presence and temporary codes must not rewrite storage")
    }
    let encoded = try JSONEncoder().encode(saved)
    let json = String(decoding: encoded, as: UTF8.self)
    try check(![owner, guest, mac, other, privateMessage].contains(where: json.contains),
              "saved credentials and chat replay information contain no plaintext bearer tokens or messages")
    let decoded = try JSONDecoder().decode(ClassroomRoster.Snapshot.self, from: encoded)
    try check((try? ClassroomRoster(code: code + "X", restoring: decoded)) == nil,
              "a snapshot cannot attach to another room")
    roster = try ClassroomRoster(code: code, restoring: decoded)
    let seats = roster.seats(at: 1)
    try check(roster.snapshot == saved && seats.map(\.id) == [a, b] && seats.first?.profile == profile,
              "round trip preserves seat order and profile")
    try check(seats.allSatisfy { $0.isAway && $0.bubble == nil }, "all seats await live confirmation")
    try check(act(.poll, a, other, 0, at: 1).error == "unauthorized", "restored owner identity validated")
    try check(act(.say, a, mac, 8, at: 1, text: privateMessage).seats.first?.bubble == nil, "acknowledged message stays hidden")
    try check(act(.claimSpeaker, b, other, 0, at: 1, pin: pending).error == "invalidPairing", "pending PIN expires at restart")
    try check(act(.claimSpeaker, a, other, 0, at: 1, pin: pin).error == "invalidPairing", "consumed PIN cannot authorize a new Mac")
    try check(act(.claimSpeaker, a, mac, 0, at: 1, pin: pin).error == nil, "lost claim reply remains retryable for original Mac")
    try check(act(.studyPulse, a, mac, 0, at: 1).seats.first?.isAway == false, "paired Mac can renew lease")
    try check(act(.poll, b, guest, 0, at: 1).seats.last?.isAway == true, "owner poll preserves explicit away")
    try check(act(.back, b, guest, 3, at: 1).seats.last?.isAway == false, "explicit return resumes second seat")
    try check(act(.say, a, mac, 8, at: 1, text: "different").error == "stale", "Mac sequence still guarded")
    let retry = act(.say, a, owner, 6, at: 1, text: "cafe\u{301}")
    try check(retry.error == nil && retry.seats.first?.bubble == nil, "equivalent text retry stays acknowledged after restart")
    try check(act(.away, a, owner, 4, at: 1).error == "stale", "older membership sequence still blocked")
    try check(act(.join, departed, other, 10, at: 1).error == "stale", "a delayed join cannot restore a removed seat")
    try check(act(.join, departed, other, 12, at: 1).error == nil, "a new join after permanent departure works")
    print("Roster recovery passed: seat order, profile, authorization, away, pairing, message replay and departure sequences.")
  }
}
