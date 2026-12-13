import CryptoKit
import Foundation

@MainActor
private final class Fixture {
  let first = ClassroomCode.make()
  let second = ClassroomCode.make()
  var online = true
  var loseNextReply: ClassroomAction?
  var rejectNextJoin = false
  var pairingClockOffset: TimeInterval = 0
  var stampServerTime = true
  var suspendNextPoll = false
  var heldPoll: CheckedContinuation<Void, Never>?
  var holdNextRejectedEdit = false
  var heldRejectedEdit: CheckedContinuation<Void, Never>?
  var legacyRejectsProfile = false
  var omitsProfile = false
  var holdLeaves = 0
  var leaveContinuations: [CheckedContinuation<Void, Never>] = []
  private(set) var requests: [ClassroomRequest] = []
  lazy var firstRoom = ClassroomRoster(code: first)
  lazy var secondRoom = ClassroomRoster(code: second)

  func send(_ request: ClassroomRequest, to address: ClassroomAddress) async throws -> ClassroomResponse {
    requests.append(request)
    guard online else { throw URLError(.notConnectedToInternet) }
    if request.action == .join, rejectNextJoin {
      rejectNextJoin = false
      return ClassroomResponse(seats: [], error: "full")
    }
    if request.action == .leave, holdLeaves > 0 {
      holdLeaves -= 1
      await withCheckedContinuation { leaveContinuations.append($0) }
    }
    var response: ClassroomResponse
    if legacyRejectsProfile && request.action == .profile { response = .init(seats: [], error: "invalidRequest") }
    else if address.code == first { response = firstRoom.apply(request, at: 0).1 }
    else { response = secondRoom.apply(request, at: 0).1 }
    if request.action == .poll, suspendNextPoll {
      suspendNextPoll = false
      await withCheckedContinuation { heldPoll = $0 }
    }
    if request.action == .profile, response.error != nil, holdNextRejectedEdit {
      holdNextRejectedEdit = false
      await withCheckedContinuation { heldRejectedEdit = $0 }
    }
    if request.action == .pairing {
      response.serverTime = stampServerTime ? Date().addingTimeInterval(pairingClockOffset) : nil
      response.pairingExpiresAt = response.pairingExpiresAt?.addingTimeInterval(pairingClockOffset)
    }
    if omitsProfile {
      response = ClassroomResponse(seats: response.seats.map { original in
        var seat = original; seat.profile = nil; return seat
      }, error: response.error, membershipSequence: response.membershipSequence)
    }
    if loseNextReply == request.action { loseNextReply = nil; throw URLError(.networkConnectionLost) }
    return response
  }
}

@main
private struct Checks {
  @MainActor
  static func wait(_ condition: () -> Bool, _ description: String) async {
    let deadline = ContinuousClock.now.advanced(by: .seconds(4))
    while !condition(), ContinuousClock.now < deadline {
      try? await Task.sleep(for: .milliseconds(10))
    }
    precondition(condition(), description)
  }

  @MainActor
  static func switchInvitations(_ url: URL) async {
    let host = Fixture()
    func launch() -> ClassroomPhoneClient {
      let phone = ClassroomPhoneClient(storageURL: url, exchange: host.send)
      phone.setForeground(true)
      return phone
    }

    var phone = launch()
    phone.nickname = "小雪"
    phone.receiveInvitation(host.first)
    precondition(phone.entry == host.first && phone.currentCode == nil && !phone.joining)
    phone.join()
    await wait({ phone.currentCode == host.first && !phone.joining && !phone.working }, "first invitation joins through the usual form")
    let original = host.firstRoom.seats(at: 0)
    phone.receiveInvitation(nil)
    phone.receiveInvitation("bad")
    phone.receiveInvitation(host.first.lowercased())
    precondition(phone.switchInvitation == nil && !phone.hasDepartures)

    phone.receiveInvitation(host.second.lowercased())
    let offer = ClassroomPhoneClient.SwitchInvitation(current: host.first, invited: host.second)
    precondition(phone.switchInvitation == offer && phone.currentCode == host.first)
    phone.setForeground(false)
    phone = launch()
    precondition(phone.switchInvitation == offer)
    phone.keepCurrentRoom(offer)
    precondition(phone.switchInvitation == nil && !phone.hasDepartures && phone.currentCode == host.first)
    precondition(host.firstRoom.seats(at: 0) == original && host.secondRoom.seats(at: 0).isEmpty)
    phone.receiveInvitation(host.second)
    phone.receiveInvitation(ClassroomCode.make())
    phone.openInvitedRoom(offer)
    precondition(phone.currentCode == host.first && !phone.hasDepartures, "a superseded invitation cannot remove a seat")

    await wait({ !phone.working }, "initial room settled")
    host.suspendNextPoll = true
    phone.retry()
    await wait({ host.heldPoll != nil }, "hold the original room's poll")
    phone.receiveInvitation(host.second)
    host.online = false
    phone.openInvitedRoom(offer)
    precondition(phone.switchInvitation == nil && phone.entry == host.second && phone.currentCode == nil)
    precondition(phone.hasDepartures && phone.seats.isEmpty)
    phone.setForeground(false)
    phone = launch()
    precondition(phone.entry == host.second && phone.nickname == "小雪" && phone.currentCode == nil)
    precondition(host.secondRoom.seats(at: 0).isEmpty, "opening a room never joins before confirming the form")

    host.online = true
    host.holdLeaves = 1
    phone.setForeground(false)
    phone.setForeground(true)
    await wait({ !host.leaveContinuations.isEmpty }, "keep old room leave acknowledgement pending")
    host.rejectNextJoin = true
    phone.join()
    await wait({ phone.currentCode == nil && phone.message.contains("已滿") }, "full room retains the invitation for retry")
    precondition(phone.entry == host.second)
    host.heldPoll?.resume()
    host.heldPoll = nil
    host.leaveContinuations.removeFirst().resume()
    await wait({ !phone.hasDepartures }, "old leave completed")
    precondition(phone.message.contains("已滿") && phone.entry == host.second, "late old-room leave must not overwrite the new room's rejection")
    phone.setForeground(false)
    phone = launch()
    precondition(phone.entry == host.second)
    phone.join()
    await wait({ phone.currentCode == host.second && !phone.joining && !phone.working }, "retry new room after rejection and relaunch")
    precondition(phone.currentCode == host.second && phone.seats == host.secondRoom.seats(at: 0))
    precondition(host.firstRoom.seats(at: 0).isEmpty && phone.seats.count == 1)
    phone.setForeground(false)
    print("PASS cross-room invite confirmation, keep current room, stale prompts, offline handoff, relaunch and delayed original-room replies")
  }

  @MainActor
  static func rejectedProfiles(_ url: URL) async {
    let host = Fixture()
    let look = ClassroomLook(fur: "cocoa", outfit: "scarf"), otherLook = ClassroomLook(fur: "honey", outfit: "hoodie")
    let future = Date().addingTimeInterval(Double(ClassroomRules.shared.maximumGoalLifetimeSeconds) * 2)
    func launch() -> ClassroomPhoneClient {
      let phone = ClassroomPhoneClient(storageURL: url, exchange: host.send)
      phone.setForeground(true)
      return phone
    }
    var phone = launch()
    phone.entry = host.first; phone.nickname = "測試吉娃娃"
    precondition(phone.saveProfile(look: look, text: "手機的日期太晚", done: false, at: future))
    host.online = false; phone.join()
    await wait({ phone.joining && !phone.working }, "pending offline join saved")
    phone.setForeground(false); host.online = true; phone = launch()
    await wait({ phone.currentCode == nil && phone.message.contains("修改後再加入") }, "real host invalidProfile terminates restored join")
    let initialJoinCount = host.requests.filter { $0.action == .join }.count
    phone.retry(); phone.setForeground(false); phone.setForeground(true)
    precondition(host.requests.filter { $0.action == .join }.count == initialJoinCount)
    precondition(phone.entry == host.first && phone.nickname == "測試吉娃娃" && phone.profile().look == look)
    precondition(host.firstRoom.seats(at: 0).isEmpty && phone.canEditProfile)
    precondition(phone.saveProfile(look: look, text: "確認過的目標", done: false))
    phone.join()
    await wait({ !phone.pendingChange && phone.seats.count == 1 }, "corrected settings allow rejoin")
    let accepted = phone.profile()
    let initialJoin = host.requests.last { $0.action == .join }!

    // Simulate an outgoing edit persisted by the version before the accepted profile cache existed.
    host.online = false
    precondition(phone.saveProfile(look: otherLook, text: "舊版本尚未送達的目標", done: true, at: future))
    await wait({ phone.pendingChange && !phone.working }, "old edit waits offline")
    phone.setForeground(false)
    var raw = try! JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    var oldMembership = raw["membership"] as! [String: Any]
    raw["profile"] = oldMembership.removeValue(forKey: "pendingProfile")
    oldMembership.removeValue(forKey: "confirmedProfile"); raw["membership"] = oldMembership
    try! JSONSerialization.data(withJSONObject: raw).write(to: url, options: .atomic)
    host.online = true; phone = launch()
    await wait({ !phone.working && !phone.pendingChange && phone.seats.first?.profile == accepted }, "legacy journal immediately reconciles rejected edit by polling the real host")
    precondition(phone.currentCode == host.first && phone.profile() == accepted)
    precondition(host.requests.suffix(2).map(\.action) == [.profile, .poll])
    phone.setForeground(false); phone = launch()
    await wait({ phone.seats.count == 1 }, "rollback persisted after launch")
    precondition(phone.profile() == accepted)

    host.legacyRejectsProfile = true
    precondition(phone.saveProfile(look: otherLook, text: "舊版不支援", done: true))
    await wait({ !phone.working && !phone.pendingChange && phone.profile() == accepted }, "older gateway invalidRequest restores confirmed profile")
    host.legacyRejectsProfile = false

    let newer = ClassroomRequest(code: initialJoin.code, memberID: initialJoin.memberID, credential: initialJoin.credential, name: nil, action: .profile, sequence: 80,
                             profile: ClassroomProfile(look: otherLook, goal: nil))
    precondition(host.firstRoom.apply(newer, at: 0).1.error == nil)
    precondition(phone.saveProfile(look: look, text: "過期編輯", done: true))
    await wait({ !phone.pendingChange && phone.profile() == newer.profile }, "real stale response adopts higher-sequence profile without overwriting it")
    phone.retry()
    await wait({ !phone.working }, "poll after stale profile")
    precondition(host.firstRoom.seats(at: 0).first?.profile == newer.profile)

    host.holdNextRejectedEdit = true
    precondition(phone.saveProfile(look: look, text: "延遲被拒絕", done: false, at: future))
    await wait({ host.heldRejectedEdit != nil }, "hold real rejection")
    precondition(phone.saveProfile(look: look, text: "後來修改的目標", done: true))
    await wait({ !phone.working && phone.seats.first?.profile?.goal?.text == "後來修改的目標" }, "later intent succeeds while rejection is in flight")
    host.heldRejectedEdit?.resume(); host.heldRejectedEdit = nil
    try? await Task.sleep(for: .milliseconds(30))
    let finalProfile = phone.profile()
    precondition(finalProfile.goal?.text == "後來修改的目標" && finalProfile.goal?.done == true)
    let leave = ClassroomRequest(code: newer.code, memberID: newer.memberID, credential: newer.credential, name: nil, action: .leave, sequence: 110)
    precondition(host.firstRoom.apply(leave, at: 0).1.error == nil)
    precondition(phone.saveProfile(look: otherLook, text: "座位已移除", done: false))
    await wait({ phone.currentCode == nil && !phone.working }, "terminal notMember clears seat")
    precondition(phone.profile() == finalProfile && phone.seats.isEmpty && phone.nickname == "測試吉娃娃")
    // A host predating profiles still accepts seats. Its missing field cannot erase the
    // reusable outfit and goal this phone already synchronized with a newer host.
    host.omitsProfile = true; host.legacyRejectsProfile = true
    phone.entry = host.second; phone.join()
    await wait({ !phone.working && phone.currentCode == host.second && phone.seats.count == 1 }, "legacy host accepts seat without profile")
    precondition(phone.profile() == ClassroomProfile() && phone.seats[0].profile == nil)
    phone.setForeground(false); phone = launch()
    await wait({ !phone.working && phone.seats.count == 1 }, "legacy host confirmed through relaunch")
    precondition(phone.saveProfile(look: otherLook, text: "舊版拒絕的草稿", done: false))
    await wait({ !phone.working && !phone.pendingChange && phone.profile() == ClassroomProfile() }, "old host rejection shows actual default appearance")
    phone.leave(); await wait({ !phone.hasDepartures }, "leave legacy room")
    precondition(phone.profile() == finalProfile)
    host.omitsProfile = false; host.legacyRejectsProfile = false
    phone.entry = host.first; phone.join()
    await wait({ !phone.pendingChange && phone.seats.first?.profile == finalProfile }, "new room receives saved accepted preference after legacy room")
    phone.setForeground(false)
    print("PASS rejected join/rejoin, real invalidProfile, legacy journal + invalidRequest, authoritative rollback, stale ordering, delayed rejection, terminal notMember, and preservation through a legacy host.")
  }

  @MainActor
  static func pushHeaders() throws {
    let room = ClassroomAddress(input: ClassroomCode.make())!
    let tunnel = ClassroomAddress(input: "other-host/" + room.code)!
    let header = "X-StudyBuddy-Widget-Token"
    let fixture = String(repeating: "bc", count: 32)
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let subscription = ClassroomWidgetSubscription(directory: directory)
    let enrolled = subscription.record(fixture)!
    let repeatPoll = subscription.record(fixture)!
    let rotated = subscription.record("cd", at: .distantPast)!
    let removal = subscription.record("", at: .distantPast)!
    precondition(enrolled == repeatPoll && rotated.version > repeatPoll.version && removal.version > rotated.version)
    func headerValue(_ action: ClassroomAction, _ token: String?, _ address: ClassroomAddress) throws -> String? {
      let request = ClassroomRequest(code: address.code, memberID: UUID(), credential: "fixture",
                                     name: nil, action: action, sequence: 1)
      let enrollment = token.flatMap { subscription.record($0) }
      let query = try ClassroomTransport.remoteRequest(request, to: address, enrollment: enrollment)
      let data = query.httpBody!
      precondition(!String(decoding: data, as: UTF8.self).contains(fixture))
      let version = query.value(forHTTPHeaderField: "X-StudyBuddy-Widget-Version")
      precondition((version != nil) == (query.value(forHTTPHeaderField: header) != nil))
      return query.value(forHTTPHeaderField: header)
    }
    for action in [ClassroomAction.join, .poll] {
      let enrolled = try headerValue(action, fixture, room)
      let removed = try headerValue(action, "", room)
      let unknown = try headerValue(action, nil, room)
      let direct = try headerValue(action, fixture, tunnel)
      precondition(enrolled == fixture && removed == "clear" && unknown == nil && direct == nil)
    }
    for action in [ClassroomAction.watch, .leave, .away, .back, .pairing, .say, .profile, .studyPulse, .claimSpeaker] {
      let value = try headerValue(action, fixture, room)
      precondition(value == nil)
    }
    print("PASS widget enrollment, removal, and unknown state use only the first-party join/poll header")
  }

  @MainActor
  static func widgetTokenChanges() async {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let subscription = ClassroomWidgetSubscription(directory: directory)
    var pending: [CheckedContinuation<String?, Never>] = []
    var confirmations = 0
    let resolver = ClassroomWidgetPushRegistration(subscription: subscription, readToken: {
      await withCheckedContinuation { pending.append($0) }
    })
    resolver.didResolve = { confirmations += 1 }
    precondition(resolver.current() == nil)
    await wait({ pending.count == 1 }, "initial lookup without callback")
    pending.removeFirst().resume(returning: nil)
    await wait({ _ = resolver.current(); return pending.count == 1 }, "transient unknown retries")
    pending.removeFirst().resume(returning: "ab")
    await wait({ confirmations == 1 }, "token resolves")
    let first = resolver.current()!
    precondition(first.token == "ab")

    _ = subscription.record("cd")
    precondition(resolver.current() == nil)
    await wait({ pending.count == 1 }, "rotation lookup")
    let oldLookup = pending.removeFirst()
    _ = subscription.record("")
    precondition(resolver.current() == nil)
    await wait({ pending.count == 1 }, "configuration changed during lookup")
    pending.removeFirst().resume(returning: "")
    await wait({ confirmations == 2 }, "removal callback")
    oldLookup.resume(returning: "cd")
    await Task.yield()
    precondition(resolver.current()?.token == "" && resolver.current()!.version > first.version && confirmations == 2)
    resolver.invalidate()
    precondition(resolver.current() == nil)
    await wait({ pending.count == 1 }, "foreground restart revalidates")
    pending.removeFirst().resume(returning: "ef")
    await wait({ confirmations == 3 }, "reinstall reconciles")
    precondition(resolver.current()?.token == "ef")
    print("PASS foreground discovery, retry, rotation/removal races, and revalidation after suspension")
  }

  @MainActor
  static func backgroundSubscriptions() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let phone = ClassroomWidgetSubscription(directory: directory)
    let widget = ClassroomWidgetSubscription(directory: directory)
    let room = ClassroomAddress(input: ClassroomCode.make())!
    let member = UUID(), credential = UUID().uuidString
    let scope = ClassroomWidgetSubscription.Scope(address: room, memberID: member, credential: credential)!
    let tunnel = ClassroomAddress(input: "other-host/" + room.code)!
    precondition(ClassroomWidgetSubscription.Scope(address: tunnel, memberID: member, credential: credential) == nil)
    phone.setScope(scope)

    var requests: [URLRequest] = []
    func success(_ query: URLRequest) async throws -> Bool { requests.append(query); return true }
    let initial = widget.callback(token: Data([0xab, 0xef]), installed: true)!
    await widget.deliver(initial, send: success)
    let query = requests[0]
    let proof = SHA256.hash(data: Data(("StudyBuddy.widget.proof.v1/" + credential).utf8)).map { String(format: "%02x", $0) }.joined()
    let body = try JSONDecoder().decode([String: String].self, from: query.httpBody!)
    precondition(body == ["action": "widgetSubscription", "code": room.code, "memberID": member.uuidString])
    precondition(query.url == ClassroomRules.shared.directoryURL.appendingPathComponent("v1/directory"))
    precondition(query.value(forHTTPHeaderField: "X-StudyBuddy-Widget-Proof") == proof)
    precondition(query.value(forHTTPHeaderField: "X-StudyBuddy-Widget-Token") == "abef")
    precondition(widget.callback(token: Data(), installed: true) == nil && widget.version == initial.enrollment.version)
    let stored = try Data(contentsOf: directory.appendingPathComponent("state.json"))
    precondition(!String(decoding: stored, as: UTF8.self).contains(credential))
    precondition(!String(decoding: stored, as: UTF8.self).contains(#""abef""#))
    precondition(widget.callback(token: Data([0xab, 0xef]), installed: true) == nil)

    let removed = widget.callback(token: Data(), installed: false)!
    await widget.deliver(removed) { _ in throw URLError(.networkConnectionLost) }
    await widget.retry(readToken: { fatalError("last-widget removal does not need push info") }, send: success)
    precondition(requests.count == 2 && requests[1].value(forHTTPHeaderField: "X-StudyBuddy-Widget-Token") == "clear")

    // An acknowledgement for an obsolete room or version cannot mark the new state as sent.
    let rotated = widget.callback(token: Data([0xba]), installed: true)!
    await widget.deliver(rotated) { _ in phone.setScope(nil); return true }
    await widget.deliver(rotated) { _ in fatalError("sent a queued subscription after permanent leave") }
    let other = ClassroomWidgetSubscription.Scope(address: ClassroomAddress(input: ClassroomCode.make())!,
                                                   memberID: member, credential: UUID().uuidString)!
    phone.setScope(other)
    await widget.deliver(rotated) { _ in fatalError("sent an old proof after changing rooms") }
    await widget.retry(wakeID: rotated.wakeID, readToken: { fatalError("obsolete room wake looked up token") }) { _ in
      fatalError("obsolete background wake sent a subscription")
    }
    await widget.retry(readToken: { nil }) { _ in fatalError("unknown push info removed a configured widget") }
    await widget.retry(readToken: { Data([0xba]) }, send: success)
    precondition(requests.count == 3 && requests[2].value(forHTTPHeaderField: "X-StudyBuddy-Widget-Proof") == other.proof)

    let version = widget.version!
    var children: [(Process, Pipe)] = []
    for token in ["aa", "bb"] {
      let process = Process(), pipe = Pipe()
      process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
      process.arguments = ["--widget-token", directory.path, token]
      process.standardOutput = pipe
      try process.run()
      children.append((process, pipe))
    }
    var versions = Set<Int>()
    for (child, pipe) in children {
      child.waitUntilExit()
      precondition(child.terminationStatus == 0)
      let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
      versions.insert(Int(output.trimmingCharacters(in: .whitespacesAndNewlines))!)
    }
    precondition(versions.count == 2 && versions.min()! > version && widget.version == versions.max())
    precondition(phone.record("stale", expectedVersion: version) == nil)
    print("PASS extension-only rotation and removal, bounded retry, scoped proof, leave/switch, and two-process version ordering")
  }

  @MainActor
  static func main() async {
    if CommandLine.arguments.count == 4 && CommandLine.arguments[1] == "--widget-token" {
      let journal = ClassroomWidgetSubscription(directory: URL(fileURLWithPath: CommandLine.arguments[2]))
      print(journal.record(CommandLine.arguments[3])!.version)
      return
    }
    try! await backgroundSubscriptions()
    try! pushHeaders()
    await widgetTokenChanges()
    let url = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("device/room.json")
    await switchInvitations(url.deletingLastPathComponent().appendingPathComponent("invites.json"))
    await rejectedProfiles(url.deletingLastPathComponent().appendingPathComponent("rejections.json"))
    let fixture = Fixture()
    let rules = ClassroomRules.shared
    let shortCode = ClassroomAddress(input: fixture.first)!
    let invite = rules.directoryURL.absoluteString + "/#" + fixture.first
    precondition(shortCode == ClassroomAddress(input: invite) && shortCode.remoteURL == nil)
    let oldOrigin = "https://old-classroom." + rules.tunnelDomain
    let oldInvitation = ClassroomAddress(input: "old-classroom/" + fixture.first)!
    precondition(oldInvitation.remoteURL?.absoluteString == oldOrigin)
    precondition(oldInvitation == ClassroomAddress(input: oldOrigin + "/#" + fixture.first))
    precondition(ClassroomAddress(input: "https://example.com/#" + fixture.first) == nil)
    func launch() -> ClassroomPhoneClient {
      let phone = ClassroomPhoneClient(storageURL: url, exchange: fixture.send)
      phone.setForeground(true)
      return phone
    }
    var phone = launch()
    phone.entry = invite
    phone.nickname = "阿豆"
    let initialLook = ClassroomLook(fur: "cocoa", outfit: "hoodie")
    precondition(phone.saveProfile(look: initialLook, text: "完成閱讀筆記 📖", done: false))
    precondition(phone.profile().look == initialLook && phone.currentCode == nil)
    fixture.loseNextReply = .join
    phone.join()
    await wait({ !phone.working && phone.joining && !phone.message.isEmpty }, "persist unacknowledged join")
    let lost = fixture.requests.last!
    precondition(fixture.firstRoom.seats(at: 0).count == 1)
    phone.setForeground(false)
    phone = launch()
    await wait({ !phone.joining && phone.seats.count == 1 }, "retry join after relaunch")
    let ack = fixture.requests.last!
    precondition(lost.sequence == ack.sequence && lost.credential == ack.credential && lost.memberID == ack.memberID)

    precondition(phone.seats.first?.profile == phone.profile(), "pre-join style and goal must survive relaunch")
    fixture.suspendNextPoll = true
    phone.retry()
    await wait({ fixture.heldPoll != nil }, "captured earlier poll")
    let nextLook = ClassroomLook(fur: "honey", outfit: "scarf")
    fixture.loseNextReply = .profile
    precondition(phone.saveProfile(look: nextLook, text: "再算兩題 🐕", done: false))
    await wait({ !phone.working && phone.pendingChange }, "lost profile acknowledgement queued")
    let sent = fixture.requests.last!
    precondition(sent.action == .profile && sent.profile?.look == nextLook)
    fixture.heldPoll?.resume()
    fixture.heldPoll = nil
    try? await Task.sleep(for: .milliseconds(30))
    precondition(phone.profile().look == nextLook && phone.pendingChange, "old poll overwrote edited goal")
    phone.setForeground(false)
    phone = launch()
    await wait({ !phone.pendingChange && phone.seats.first?.profile?.look == nextLook }, "edit replayed after relaunch")
    precondition(fixture.requests.last?.sequence == sent.sequence && phone.seats.count == 1)
    phone.toggleGoal()
    await wait({ phone.seats.first?.profile?.goal?.done == true }, "done shared to classroom")
    phone.toggleGoal()
    await wait({ phone.seats.first?.profile?.goal?.done == false }, "undo goal completion")
    let clean = ClassroomPhoneClient(storageURL: url.deletingLastPathComponent().appendingPathComponent("other-device.json"), exchange: fixture.send)
    var localCal = Calendar(identifier: .gregorian)
    localCal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
    let springDay = localCal.date(from: DateComponents(year: 2027, month: 3, day: 14))!
    let nextMidnight = localCal.date(from: DateComponents(year: 2027, month: 3, day: 15))!
    precondition(clean.saveProfile(look: initialLook, text: "午夜到期", done: false, at: springDay, calendar: localCal))
    precondition(nextMidnight.timeIntervalSince(springDay) == 23 * 3600)
    precondition(clean.profile(at: springDay).goal?.expiresAt == nextMidnight)
    precondition(clean.profile(at: nextMidnight).goal == nil && clean.profile(at: nextMidnight).look == initialLook)
    precondition(!clean.saveProfile(look: initialLook, text: String(repeating: "讀", count: rules.maxGoalLength + 1), done: false))
    precondition(phone.saveProfile(look: nextLook, text: "", done: false))
    await wait({ !phone.pendingChange && phone.seats.first?.profile?.goal == nil }, "remove goal without losing outfit")
    print("PASS iPhone pre-join outfit and goal, lost edit acknowledgement/relaunch, late poll, complete/undo/remove, daylight-saving midnight")
    let beforePair = try! Data(contentsOf: url)
    fixture.pairingClockOffset = -7 * 3600
    let pair = try! await phone.requestPairing()
    fixture.pairingClockOffset = 9 * 3600
    let pairAgain = try! await phone.requestPairing()
    precondition(pair.code == pairAgain.code && pair.code.utf8.count == ClassroomRules.shared.pairingLength)
    fixture.pairingClockOffset = 0
    fixture.stampServerTime = false
    let legacy = try! await phone.requestPairing()
    for value in [pair, pairAgain, legacy] {
      let remaining = ContinuousClock.now.duration(to: value.deadline)
      precondition(remaining > .seconds(ClassroomRules.shared.pairingSeconds - 3)
                   && remaining <= .seconds(ClassroomRules.shared.pairingSeconds), "PIN lifetime under clock skew")
    }
    precondition(try! Data(contentsOf: url) == beforePair, "Pairing codes must not be written to the phone journal")
    precondition(fixture.firstRoom.seats(at: 0).map(\.id) == [lost.memberID])
    precondition(fixture.firstRoom.seats(at: 0).first?.bubble == nil, "Requesting a PIN must never send a message")

    phone.changePresence()
    await wait({ phone.isAway }, "temporary leave kept the desk")
    phone.setForeground(false)
    phone = launch()
    await wait({ phone.seats.first?.isAway == true }, "relaunch must retain explicit away")
    phone.changePresence()
    await wait({ !phone.isAway && phone.seats.first?.id == lost.memberID }, "return to the same desk")

    fixture.online = false
    phone.leave()
    await wait({ phone.currentCode == nil && phone.hasDepartures }, "queue offline permanent leave")
    precondition(fixture.firstRoom.seats(at: 0).count == 1)
    phone.setForeground(false)
    phone = launch()
    precondition(phone.hasDepartures)
    fixture.online = true
    phone.entry = fixture.second
    phone.nickname = "阿豆"
    phone.join()
    await wait({ phone.currentCode == fixture.second && phone.seats.count == 1 }, "new room should not be blocked by old leave")
    phone.retry()
    await wait({ !phone.hasDepartures && fixture.firstRoom.seats(at: 0).isEmpty }, "redeliver offline leave")
    precondition(fixture.secondRoom.seats(at: 0).first?.id == lost.memberID)

    fixture.loseNextReply = .leave
    phone.leave()
    await wait({ fixture.secondRoom.seats(at: 0).isEmpty && phone.hasDepartures }, "lost leave acknowledgement")
    phone.setForeground(false)
    phone = launch()
    await wait({ !phone.hasDepartures && phone.currentCode == nil }, "acknowledge idempotent leave")
    precondition(fixture.requests.filter({ $0.action == .join && $0.code == fixture.second }).first?.credential != lost.credential)
    let retired = fixture.requests.last!
    phone.entry = fixture.second
    phone.nickname = "阿豆"
    phone.join()
    await wait({ fixture.secondRoom.seats(at: 0).count == 1 && !phone.joining }, "rejoin a room after giving up the old seat")
    let newJoin = fixture.requests.last!
    precondition(newJoin.memberID == retired.memberID && newJoin.credential != retired.credential)
    let originalLeaves = fixture.requests.filter { $0.action == .leave }.count
    fixture.holdLeaves = 2
    phone.leave()
    await wait({ fixture.leaveContinuations.count == 1 }, "simulate a suspended network response")
    phone.setForeground(false)
    phone.setForeground(true)
    await wait({ fixture.leaveContinuations.count == 2 }, "relaunch departure immediately while canceled request is still unwinding")
    fixture.leaveContinuations.removeFirst().resume()
    try? await Task.sleep(for: .milliseconds(30))
    phone.retry()
    try? await Task.sleep(for: .milliseconds(30))
    precondition(fixture.requests.filter { $0.action == .leave }.count == originalLeaves + 2,
                 "old leave callback must not clear the new retry")
    fixture.leaveContinuations.removeFirst().resume()
    await wait({ !phone.hasDepartures && fixture.secondRoom.seats(at: 0).isEmpty }, "fast foreground retry removed the desk")
    phone.setForeground(false)
    print("PASS iPhone: lost join acknowledgement, app relaunch, stable identity, temporary leave/return, offline permanent leave, new room, retry lost leave, room-scoped credentials, skewed PIN deadlines, legacy host, foreground leave replay, no stored pairing secret")
  }
}
