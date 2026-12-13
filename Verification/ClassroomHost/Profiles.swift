import Foundation

extension Checks {
  static func checkProfiles() throws {
    let code = ClassroomCode.make(), member = UUID(), visitor = UUID()
    let token = UUID().uuidString, friend = UUID().uuidString
    let start = Date(timeIntervalSinceReferenceDate: 827_000_000)
    var date = start
    var host = ClassroomRoster(code: code, wallClock: { date })
    func send(_ action: ClassroomAction, _ seq: Int, _ profile: ClassroomProfile? = nil,
              id: UUID = member, credential: String = token) -> ClassroomResponse {
      var request = ClassroomRequest(code: code, memberID: id, credential: credential,
                                    name: "同學", action: action, sequence: seq)
      request.profile = profile
      return host.apply(request, at: date.timeIntervalSince(start)).1
    }

    let look = ClassroomLook(fur: "cocoa", outfit: "scarf")
    let goal = ClassroomStudyGoal(text: "  完成電路分析習題  ", done: false, expiresAt: start.addingTimeInterval(15))
    var profile = ClassroomProfile(look: look, goal: goal)
    let initial = send(.join, 1, profile)
    try check(initial.seats.first?.profile?.goal?.text == "完成電路分析習題", "study goal visible on join")
    try check(send(.join, 1, id: visitor, credential: friend).seats.last?.profile == nil, "legacy join has no profile")
    try check(send(.profile, 2, profile, credential: friend).error == "unauthorized", "another classmate cannot edit a goal")
    profile.goal?.done = true
    try check(send(.profile, 2, profile).seats.first?.profile?.goal?.done == true, "report goal complete")
    try check(send(.profile, 2, profile).error == nil, "retry profile update")
    var competing = profile
    competing.goal?.done = false
    try check(send(.profile, 2, competing).error == "stale", "competing edits at the same revision cannot be acknowledged")
    try check(send(.profile, 1, profile).error == "stale", "late edits cannot overwrite a new goal")
    var bad = profile
    bad.look.fur = "unknown"
    try check(send(.profile, 3, bad).error == "invalidProfile", "invalid look rejected")
    bad = profile
    bad.goal?.text = String(repeating: "字", count: ClassroomRules.shared.maxGoalLength+1)
    try check(send(.profile, 3, bad).error == "invalidProfile", "limit goal length")
    try check(send(.away, 3).error == nil, "a rejected change leaves next sequence usable")
    try check(host.nextChange(after: 0) == 15, "goals also expire on temporarily away desks")
    date = start.addingTimeInterval(15)
    let nextDay = send(.watch, 0).seats.first
    try check(nextDay?.profile?.look == look && nextDay?.profile?.goal == nil, "clothing survives midnight, daily goal expires")
    let changed = ClassroomProfile(look: .init(fur: "honey", outfit: "jersey"))
    try check(send(.profile, 4, changed).seats.first?.isAway == true, "editing clothes cannot resume a seat")
    let pinResponse = send(.pairing, 4)
    let mac = UUID().uuidString
    var pair = ClassroomRequest(code: code, memberID: member, credential: mac, name: nil, action: .claimSpeaker, sequence: 0)
    pair.pairingCode = pinResponse.pairingCode
    try check(host.apply(pair, at: 15).1.error == nil, "paired Mac can report presence")
    try check(send(.studyPulse, 0, credential: mac).seats.first?.isAway == true, "study pulse never overrides manual away")
    _ = send(.back, 5)
    date = date.addingTimeInterval(Double(ClassroomRules.shared.awayAfterSeconds) + 1)
    try check(send(.watch, 0).seats.first?.isAway == true, "suspended phone expires")
    try check(send(.studyPulse, 0, credential: friend).error == "unauthorized", "only paired computer can report study")
    try check(send(.studyPulse, 0, credential: mac).seats.first?.isAway == false, "paired studying Mac retains presence with phone on Home Screen")
    let legacy = Data("{\"id\":\"\(member.uuidString)\",\"name\":\"Friend\",\"isAway\":false}".utf8)
    try check(try JSONDecoder().decode(ClassroomSeat.self, from: legacy).profile == nil, "old wire and cached seats still decode")
  }
}
