import Foundation

private struct TestMember {
  let id: UUID
  let token: String
  let name: String
  init(_ name: String, id: UUID = UUID()) {
    self.name = name
    self.id = id
    self.token = UUID().uuidString + UUID().uuidString
  }

  func request(_ action: ClassroomAction, _ sequence: Int, room: String) -> ClassroomRequest {
    .init(code: room, memberID: id, credential: token, name: name, action: action, sequence: sequence)
  }
}

@main
@MainActor
struct Checks {
  struct Failure: Error, CustomStringConvertible { let description: String }
  static func check(_ ok: Bool, _ description: String) throws {
    guard ok else { throw Failure(description: description) }
  }

  static func main() async throws {
    if CommandLine.arguments.contains("--timer") {
      try await checkExpiryWithoutPolling()
      return
    }
    try checkRosterRecovery()
    if CommandLine.arguments.contains("--roster-recovery") { return }
    try checkMessages()
    try checkProfiles()
    try await checkPresenceReporter()
    let rules = ClassroomRules.shared
    let people = ["Mochi", "阿凱", "Emma", "小樹"].map { TestMember($0) }

    // Simulate network loss without making the test wait for the full foreground heartbeat lease.
    let sample = ClassroomCode.make()
    var roster = ClassroomRoster(code: sample)
    let first = people[0]
    _ = roster.apply(first.request(.join, 1, room: sample), at: 100)
    let expired = 100 + Double(rules.awayAfterSeconds) + 1
    try check(roster.seats(at: expired).first?.isAway == true, "network loss must preserve the seat")
    let recovered = roster.apply(first.request(.poll, 1, room: sample), at: expired).1
    try check(recovered.seats.first?.isAway == false, "heartbeat restores an unintentionally disconnected member")
    _ = roster.apply(first.request(.away, 2, room: sample), at: expired + 1)
    let stillAway = roster.apply(first.request(.poll, 2, room: sample), at: expired + 2).1
    try check(stillAway.seats.first?.isAway == true, "heartbeat must not undo explicit away")

    let useBonjour = CommandLine.arguments.contains("--bonjour")
    let host = ClassroomHost()
    host.open(advertise: useBonjour)
    defer { host.close() }
    for _ in 0..<100 {
      if host.port != nil || host.errorMessage != nil { break }
      try await Task.sleep(for: .milliseconds(50))
    }
    guard let port = host.port, let code = host.code else {
      throw Failure(description: "listener did not start: " + (host.errorMessage ?? "timeout"))
    }
    let origin = URL(string: "http://127.0.0.1:\(port)")!
    let url = origin.appendingPathComponent(String(rules.path.dropFirst()))
    let session = URLSession(configuration: .ephemeral)
    defer { session.invalidateAndCancel() }

    func send(_ person: TestMember, _ action: ClassroomAction, _ sequence: Int, _ override: String? = nil) async throws -> ClassroomResponse {
      var http = URLRequest(url: url, timeoutInterval: 3)
      http.httpMethod = "POST"
      http.setValue("application/json", forHTTPHeaderField: "Content-Type")
      http.httpBody = try JSONEncoder().encode(person.request(action, sequence, room: override ?? code))
      let (data, response) = try await session.data(for: http)
      let decoded = try JSONDecoder().decode(ClassroomResponse.self, from: data)
      let status = (response as? HTTPURLResponse)?.statusCode ?? 0
      try check((decoded.error == nil && status == 200) || (decoded.error != nil && status >= 400), "HTTP status must match payload")
      return decoded
    }

    let cancelled = TestMember("Cancelled before joining")
    try check(try await send(cancelled, .leave, 2).seats.isEmpty, "cancel overtakes in-flight join")
    try check(try await send(cancelled, .join, 1).error == "stale", "late join after cancellation must not create a seat")
    let watch = TestMember("screen")
    if useBonjour, let address = ClassroomAddress(input: code) {
      let transport = ClassroomTransport(localOnly: true)
      let remote = try await transport.send(watch.request(.watch, 0, room: code), to: address)
      try check(remote.error == nil && remote.seats.isEmpty, "real Bonjour discovery with the production phone client")
      print("Classroom Bonjour passed: native phone transport discovered the advertised host by room code.")
    }
    try check(try await send(watch, .watch, 0).seats.isEmpty, "watching Mac must not occupy a seat")
    for (index, p) in people.enumerated() {
      let reply = try await send(p, .join, 1)
      try check(reply.error == nil && reply.seats.map(\.id) == Array(people.prefix(index + 1)).map(\.id), "join order")
    }
    try check(host.seats.map(\.id) == people.map(\.id), "Mac overlay receives published seats for all four clients")
    let offered = try await send(first, .pairing, 1)
    let speaker = TestMember(first.name, id: first.id)
    var claim = speaker.request(.claimSpeaker, 1, room: code)
    claim.pairingCode = offered.pairingCode
    try check(host.submit(claim).error == nil, "same Mac pairs with the actual phone using the one-time PIN")
    var say = speaker.request(.say, 1, room: code)
    say.text = "一起讀書"
    try check(host.submit(say).error == nil && host.seats.first?.bubble?.text == say.text, "hosting Mac can speak through the normal authorized path")
    try check(try await send(watch, .watch, 0).seats.first?.bubble?.text == say.text, "the other Mac receives the same bubble over real HTTP")
    try check(try await send(first, .join, 1).seats.count == 4, "duplicate join must not create a desk")
    try check(try await send(people[1], .away, 2).seats[1].isAway, "away reserves original second desk")
    try check(try await send(people[1], .away, 2).seats[1].isAway, "retry same transition")
    try check(try await send(people[1], .back, 1).error == "stale", "late request does not overwrite newer intent")
    try check(try await send(TestMember("impostor", id: people[1].id), .leave, 10).error == "unauthorized", "member credential is required")
    try check(try await send(people[1], .back, 3).seats[1].isAway == false, "return to original desk")
    try check(try await send(people[1], .leave, 4).seats.map(\.id) == [people[0].id, people[2].id, people[3].id], "permanent leave compacts the desks")
    try check(try await send(people[1], .leave, 4).error == nil, "retry leave")
    try check(try await send(people[1], .join, 1).error == "stale", "replayed earlier join cannot resurrect a removed seat")
    try check(try await send(people[1], .poll, 5).error == "notMember", "poll cannot resurrect a desk")
    try check(try await send(people[1], .join, 6).seats.last?.id == people[1].id, "fresh rejoin takes a new desk at the end")
    try check(try await send(watch, .watch, 0, "BAD").error == "invalidRoom", "wrong classroom code")
    try check(try await send(TestMember("   "), .join, 1).error == "invalidRequest", "blank display name")
    for n in 4..<rules.maxSeats {
      try check(try await send(TestMember("Seat \(n + 1)"), .join, 1).error == nil, "fill room")
    }
    try check(try await send(TestMember("Overflow"), .join, 1).error == "full", "room capacity")
    try check(try await send(watch, .watch, 0).seats.count == rules.maxSeats, "additional displays can watch a full room")
    try await withThrowingTaskGroup(of: Bool.self) { group in
      for _ in 0..<(rules.maxSeats * 3) {
        group.addTask {
          let transport = URLSession(configuration: .ephemeral)
          defer { transport.invalidateAndCancel() }
          var request = URLRequest(url: url, timeoutInterval: 5)
          request.httpMethod = "POST"
          request.setValue("application/json", forHTTPHeaderField: "Content-Type")
          request.httpBody = try JSONEncoder().encode(watch.request(.watch, 0, room: code))
          let (data, http) = try await transport.data(for: request)
          let response = try JSONDecoder().decode(ClassroomResponse.self, from: data)
          return (http as? HTTPURLResponse)?.statusCode == 200 && response.seats.count == rules.maxSeats
            && response.serverTime != nil
        }
      }
      for try await accepted in group {
        try check(accepted, "full classroom handles simultaneous refreshes from phones and displays")
      }
    }
    if Bundle.main.url(forResource: "classroom-phone", withExtension: "html") != nil {
      let (html, response) = try await session.data(from: origin)
      try check((response as? HTTPURLResponse)?.statusCode == 200
        && String(decoding: html, as: UTF8.self).contains("StudyBuddyClassroom")
        && !String(decoding: html, as: UTF8.self).contains("__CLASSROOM_RULES__"), "mobile web entry point with runtime settings")
    }
    host.close()
    try check(host.code == nil && host.port == nil && host.seats.isEmpty, "closing the room clears the display")
    print("Classroom host passed: real TCP joins for four independent members, observer, away/back/leave, identity, replay ordering, capacity, lease recovery, and close.")
  }
}
