import Foundation

extension Checks {
  static func checkExpiryWithoutPolling() async throws {
    let host = ClassroomHost()
    host.open(advertise: false)
    defer { host.close() }
    for _ in 0..<100 {
      if host.code != nil { break }
      try await Task.sleep(for: .milliseconds(50))
    }
    guard let code = host.code else { throw Failure(description: "listener did not start") }
    let me = UUID(), credential = UUID().uuidString
    let join = ClassroomRequest(code: code, memberID: me, credential: credential, name: "Timer", action: .join, sequence: 1)
    let say = ClassroomRequest(code: code, memberID: me, credential: credential, name: nil, action: .say, sequence: 1, text: "Hi")
    try check(host.submit(join).error == nil && host.submit(say).error == nil, "bubble starts")
    try check(host.seats.first?.bubble?.text == "Hi", "bubble published before deadline")
    let rules = ClassroomRules.shared
    try await Task.sleep(for: .milliseconds(rules.bubbleSeconds * 1000 + 250))
    try check(host.seats.first?.bubble == nil && host.seats.first?.isAway == false, "the Mac expires a bubble without polling")
    try await Task.sleep(for: .seconds(rules.awayAfterSeconds - rules.bubbleSeconds))
    try check(host.seats.count == 1 && host.seats[0].isAway, "lease timer preserves the seat")
    print("Idle Mac timer passed: bubble expires and absent phone becomes away without any incoming request.")
  }

  static func checkMessages() throws {
    let hostNow = Date(timeIntervalSinceReferenceDate: 800_000_000)
    let pinExpiry = hostNow.addingTimeInterval(240), bubbleExpiry = hostNow.addingTimeInterval(30)
    let bubble = ClassroomBubble(id: UUID(), text: "你好", expiresAt: bubbleExpiry)
    let seat = ClassroomSeat(id: UUID(), name: "甲", isAway: false, bubble: bubble)
    let stamped = ClassroomResponse(seats: [seat], error: nil, pairingCode: "000001",
                                    pairingExpiresAt: pinExpiry, serverTime: hostNow)
    for offset in [-86_400.0, 86_400.0] {
      let localNow = hostNow.addingTimeInterval(offset)
      let response = stamped.withLocalDeadlines(receivedAt: localNow)
      try check(response.seats[0].bubble?.expiresAt.timeIntervalSince(localNow) == 30, "bubble duration with clock skew")
      try check(response.pairingExpiresAt?.timeIntervalSince(localNow) == 240, "PIN duration with clock skew")
      try check(response.withLocalDeadlines(receivedAt: hostNow).seats == response.seats, "translation happens once")
    }
    let legacy = ClassroomResponse(seats: [seat], error: nil, pairingExpiresAt: pinExpiry)
    try check(legacy.withLocalDeadlines(receivedAt: hostNow).pairingExpiresAt == pinExpiry, "legacy host has no clock baseline")
    let rules = ClassroomRules.shared
    let code = ClassroomCode.make()
    var room = ClassroomRoster(code: code)
    let a = UUID(), b = UUID()
    let pa = UUID().uuidString, pb = UUID().uuidString, ma = UUID().uuidString, mb = UUID().uuidString, newMac = UUID().uuidString

    func apply(_ action: ClassroomAction, _ person: UUID, _ token: String, _ seq: Int, _ at: Double,
               text: String? = nil, pin: String? = nil) -> ClassroomResponse {
      room.apply(.init(code: code, memberID: person, credential: token, name: person == a ? "Alice" : "Ben", action: action,
                       sequence: seq, text: text, pairingCode: pin), at: at).1
    }

    _ = apply(.join,a,pa,1,0); _ = apply(.join,b,pb,1,0)
    let issued = apply(.pairing,a,pa,1,0)
    let other = apply(.pairing,b,pb,1,0)
    guard let pin = issued.pairingCode, let otherPin = other.pairingCode else { throw Failure(description: "PIN issuance failed") }
    try check(pin.count == rules.pairingLength && pin != otherPin && pin.allSatisfy(\.isNumber)
              && issued.pairingExpiresAt != nil, "distinct expiring PINs")
    try check(apply(.pairing,a,pa,1,1).pairingCode == pin, "repeated pairing request preserves current PIN")
    try check(apply(.pairing,a,newMac,1,1).error == "unauthorized", "only seat owner sees PIN")
    try check(apply(.claimSpeaker,a,ma,1,1,pin:pin).error == nil, "claim using PIN")
    try check(apply(.claimSpeaker,a,ma,1,1,pin:pin).error == nil, "lost successful claim reply is retryable")
    try check(apply(.claimSpeaker,a,newMac,1,1,pin:pin).error == "invalidPairing", "consumed PIN cannot authorize another Mac")
    try check(apply(.away,a,ma,99,1).error == "unauthorized", "speaking token cannot move a seat")
    try check(apply(.say,b,ma,1,1,text:"Wrong seat").error == "unauthorized", "another seat's token cannot send")
    try check(apply(.say,a,ma,1,1,text:"👩‍💻 一起讀").error == nil, "valid emoji with joiner")
    let first = apply(.watch,b,pb,0,1).seats.first?.bubble
    try check(first?.text == "👩‍💻 一起讀", "bubble visible to other watchers")
    try check(apply(.say,a,ma,1,1,text:"👩‍💻 一起讀").seats.first?.bubble == first, "retry same message exactly once")
    try check(apply(.say,a,ma,1,1,text:"Changed").error == "stale", "same sequence cannot alter accepted message")
    try check(apply(.say,a,pa,1,1,text:"Fast").error == "tooFast", "paired devices share cooldown")
    try check(apply(.say,a,pa,1,4,text:"Phone message").seats.first?.bubble?.text == "Phone message", "phone speech uses its own sequence")
    try check(apply(.say,a,ma,2,8,text:"a\nb").error == "invalidRequest", "multiline messages rejected")
    try check(apply(.say,a,ma,2,8,text:String(repeating: "x", count: rules.messageLength + 1)).error == "invalidRequest", "message length")
    try check(apply(.away,a,pa,2,8).seats.first?.bubble == nil, "going away clears bubble")
    try check(apply(.say,a,ma,2,12,text:"Away").error == "away", "away seat cannot speak")
    try check(apply(.back,a,pa,3,15).seats.first?.bubble == nil, "return does not revive old bubble")
    let sendTime = 16.0
    try check(apply(.say,a,ma,2,sendTime,text:"New message").error == nil, "return allows new message")
    let afterExpiry = sendTime + Double(rules.bubbleSeconds) + 1
    _ = apply(.poll,a,pa,3,afterExpiry - 3)
    try check(apply(.watch,b,pb,0,afterExpiry).seats.first?.bubble == nil, "bubble expires while seat remains active")
    guard let secondPIN = apply(.pairing,a,pa,3,afterExpiry).pairingCode else { throw Failure(description: "second PIN") }
    try check(apply(.claimSpeaker,a,newMac,0,afterExpiry,pin:secondPIN).error == nil, "pairing a replacement Mac")
    try check(apply(.say,a,ma,3,afterExpiry,text:"Old Mac").error == "unauthorized", "re-pair revokes obsolete token")
    try check(apply(.say,a,newMac,1,afterExpiry,text:"Replacement").error == nil, "new Mac starts separate sequence")
    let later = afterExpiry + Double(rules.pairingSeconds) + 1
    try check(apply(.claimSpeaker,b,mb,1,later,pin:otherPin).error == "invalidPairing", "unclaimed PIN expires")
    guard let currentA = apply(.pairing,a,pa,3,later).pairingCode,
          let currentB = apply(.pairing,b,pb,1,later).pairingCode else { throw Failure(description: "new PINs") }
    let wrong = currentA.first == "0" ? "1" + currentA.dropFirst() : "0" + currentA.dropFirst()
    for _ in 0..<5 { try check(apply(.claimSpeaker,a,ma,0,later,pin:wrong).error == "invalidPairing", "invalid PIN") }
    try check(apply(.claimSpeaker,a,ma,0,later,pin:currentA).error == "tooFast", "temporary guess lockout for seat")
    try check(apply(.claimSpeaker,b,mb,0,later,pin:currentB).error == nil, "guess limits do not lock other desks")
    try check(apply(.claimSpeaker,a,ma,0,later+31,pin:currentA).error == nil, "lockout recovers")
    _ = apply(.leave,a,pa,4,later+32)
    try check(apply(.say,a,ma,4,later+40,text:"Ghost").error == "notMember", "leave revokes associated Mac")
    _ = apply(.join,a,pa,5,later+41)
    try check(apply(.say,a,ma,4,later+45,text:"Ghost").error == "unauthorized", "fresh seat does not inherit prior authorization")
    print("Classroom speech passed: private expiring PIN, idempotent claim, independent sender sequence, paired Mac rotation, away/leave, per-seat throttles and bubble expiry.")
  }
}
