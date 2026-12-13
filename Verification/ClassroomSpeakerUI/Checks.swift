import AppKit
import ApplicationServices
import Combine
import SwiftUI

private struct Failure: Error, CustomStringConvertible {
  let description: String
  init(_ description: String) { self.description = description }
}

private func check(_ condition: Bool, _ message: String) throws {
  guard condition else { throw Failure(message) }
}

// Keep this process's native windows transparent before WindowServer orders them.
// The same controls, responder chain and layout are exercised without touching the real cursor.
private extension NSWindow {
  @objc func fixtureOrderFrontRegardless() {
    alphaValue = 0
    fixtureOrderFrontRegardless()
  }
  @objc func fixtureMakeKeyAndOrderFront(_ sender: Any?) {
    alphaValue = 0
    fixtureMakeKeyAndOrderFront(sender)
  }
  @objc func fixtureAddChild(_ window: NSWindow, ordered: NSWindow.OrderingMode) {
    window.alphaValue = 0
    fixtureAddChild(window, ordered: ordered)
  }
  @MainActor static func keepFixturesInvisible() {
    let pairs = [(#selector(NSWindow.orderFrontRegardless), #selector(fixtureOrderFrontRegardless)),
                 (#selector(NSWindow.makeKeyAndOrderFront(_:)), #selector(fixtureMakeKeyAndOrderFront(_:))),
                 (#selector(NSWindow.addChildWindow(_:ordered:)), #selector(fixtureAddChild(_:ordered:)))]
    for (original, transparent) in pairs {
      method_exchangeImplementations(class_getInstanceMethod(NSWindow.self, original)!,
                                     class_getInstanceMethod(NSWindow.self, transparent)!)
    }
  }
}

@MainActor
private func until(_ description: String, seconds: Double = 6, _ test: () -> Bool) async throws {
  let end = Date().addingTimeInterval(seconds)
  while !test() {
    if Date() >= end { throw Failure("Timed out: " + description) }
    try await Task.sleep(for: .milliseconds(50))
  }
}

@MainActor
private func ax(_ node: NSObject, _ attribute: String) -> AnyObject? {
  let sel = NSSelectorFromString(attribute)
  guard node.responds(to: sel) else { return nil }
  return node.perform(sel)?.takeUnretainedValue()
}

@MainActor
private func descendants(_ root: NSObject) -> [NSObject] {
  var seen = Set<ObjectIdentifier>(), result: [NSObject] = []
  func walk(_ o: NSObject) {
    guard seen.insert(ObjectIdentifier(o)).inserted else { return }
    result.append(o)
    if let children = ax(o, "accessibilityChildren") as? [NSObject] {
      children.forEach(walk)
    }
    if let view = o as? NSView { view.subviews.forEach(walk) }
  }
  walk(root)
  return result
}

@MainActor
private func press(_ node: NSObject, _ name: String) throws {
  let sel = NSSelectorFromString("accessibilityPerformPress")
  guard node.responds(to: sel) else { throw Failure("No native press action: " + name) }
  typealias Press = @convention(c) (AnyObject, Selector) -> Bool
  let perform = unsafeBitCast(node.method(for: sel), to: Press.self)
  try check(perform(node, sel), "Native accessibility action failed: " + name)
}

@MainActor
private func enter(_ value: String, id: String) async throws {
  func targetField() -> (NSWindow, NSTextField)? {
    guard let window = NSApp.windows.first(where: { $0.title == "吉娃娃留言" && $0.isVisible }),
          let view = window.contentView else { return nil }
    let fields = descendants(view).compactMap { $0 as? NSTextField }.filter { $0.isEditable }
    guard let field = fields.first(where: { ($0 is NSSecureTextField) == (id == "classroom.message.pin") }) else { return nil }
    return (window, field)
  }
  try await until(id) { targetField() != nil }
  guard let (window, field) = targetField(), window.makeFirstResponder(field),
        let editor = field.currentEditor() as? NSTextView else { throw Failure("Cannot focus native field: " + id) }
  editor.selectAll(nil)
  editor.insertText(value, replacementRange: editor.selectedRange())
}

private func pressThroughAccessibility(_ desired: String) -> Bool {
  guard AXIsProcessTrusted() else { return false }
  func get(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    AXUIElementCopyAttributeValue(e, key as CFString, &value)
    return value
  }
  func scan(_ e: AXUIElement, depth: Int) -> Bool {
    guard depth < 20 else { return false }
    if let role = get(e, "AXRole") as? String, ["AXButton", "AXCheckBox"].contains(role),
       ["AXIdentifier", "AXDescription", "AXTitle"].contains(where: { get(e, $0) as? String == desired }) {
      return AXUIElementPerformAction(e, kAXPressAction as CFString) == .success
    }
    return (get(e, "AXChildren") as? [AXUIElement] ?? []).contains { scan($0, depth: depth + 1) }
  }
  return (get(AXUIElementCreateApplication(getpid()), "AXWindows") as? [AXUIElement] ?? []).contains {
    get($0, "AXTitle") as? String == "吉娃娃留言" && scan($0, depth: 0)
  }
}

@main
struct Checks {
  @MainActor static func main() {
    var done = false, failure: Error?
    Task { @MainActor in
      do { try await exercise() } catch { failure = error }
      done = true
    }
    while !done {
      _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
    }
    if let failure {
      FileHandle.standardError.write(Data(("FAIL: " + String(describing: failure) + "\n").utf8))
      exit(1)
    }
  }

  @MainActor static func displayLifecycleAndClocks(code: String) async throws {
    let local = Date(timeIntervalSinceReferenceDate: 100000), id = UUID(), bubbleID = UUID()
    for offset in [-3600.0, 3600.0] {
      let host = local.addingTimeInterval(offset)
      let seat = ClassroomSeat(id: id, name: "測試", isAway: false,
                               bubble: .init(id: bubbleID, text: "一起念書", expiresAt: host.addingTimeInterval(6)))
      var snapshot = ClassroomResponse(seats: [seat], error: nil, serverTime: host)
      let first = ClassroomDisplay.projectedSeats(in: snapshot, previous: [], receivedAt: local)
      try check(first.first?.bubble?.expiresAt == local.addingTimeInterval(6), "Host clock offset leaked into display")
      snapshot.serverTime = host.addingTimeInterval(2)
      let later = ClassroomDisplay.projectedSeats(in: snapshot, previous: first, receivedAt: local.addingTimeInterval(3))
      try check(later == first, "Polling a busy network moved an immutable message deadline")
    }
    var began = false, cancelled = false
    var display: ClassroomDisplay? = ClassroomDisplay(send: { _, _ in
      began = true
      defer { cancelled = Task.isCancelled }
      try await Task.sleep(for: .seconds(60))
      throw CancellationError()
    })
    let hasReleased = { [weak display] in display == nil }
    display?.entry = code
    display?.join()
    try await until("remote display started its pending read") { began }
    display = nil
    try await until("releasing the display cancelled its pending read") { hasReleased() && cancelled }
  }

  @MainActor static func displayOutage(code: String) async throws {
    let current = ClassroomSeat(id: UUID(), name: "Tester", isAway: false)
    let manuallyAway = ClassroomSeat(id: UUID(), name: "Away", isAway: true)
    var seats = [current, manuallyAway]
    var offline = false, closed = false, pollCount = 0, writes = 0
    let display = ClassroomDisplay { request, _ in
      if request.action != .watch { writes += 1 }
      pollCount += 1
      if offline { throw URLError(.networkConnectionLost) }
      return ClassroomResponse(seats: closed ? [] : seats, error: closed ? "invalidRoom" : nil)
    }
    defer { display.leave() }
    display.entry = code
    display.join()
    try await until("initial live roster") { display.seats == seats && display.code == code }
    let lastLivePoll = Date()
    offline = true
    try await until("failed watch marks cached roster as disconnected") { display.roster.offlineLastSeen != nil }
    guard let lastSeen = display.roster.offlineLastSeen, let metrics = ClassroomMetrics.bundled else {
      throw Failure("Missing last successful observation or metrics")
    }
    try check(lastSeen <= lastLivePoll && display.seats == seats, "Lost timestamp or changed captured attendance")
    let layout = ClassroomSceneLayout(seats: display.seats, metrics: metrics, offlineLastSeen: lastSeen)
    try check(layout.placements.map(\.id) == seats.map(\.id) &&
              layout.placements.allSatisfy { $0.head == nil && $0.bubble == nil },
              "Disconnected desks show live avatars or accept new messages")
    let panel = ClassroomPanel(metrics: metrics)
    panel.onSeatClick = { _, _ in }
    panel.update(members: seats, avoiding: nil)
    guard let window = NSApp.windows.first(where: { $0.isVisible && $0.childWindows?.contains {
      $0.contentView?.accessibilityIdentifier() == "classroom.head." + current.id.uuidString
    } == true }) else { throw Failure("No live head button on observer") }
    defer { panel.update(members: [], avoiding: nil) }
    panel.update(members: seats, avoiding: nil, offlineLastSeen: lastSeen)
    try check(window.isVisible && (window.childWindows ?? []).isEmpty, "Cached seats disappeared or retained live buttons")
    let request = ClassroomRequest(code: code, memberID: current.id, credential: "test", name: nil, action: .say, sequence: 1)
    do { _ = try await display.submit(request); throw Failure("Allowed offline message") }
    catch let e as URLError where e.code == .notConnectedToInternet {}
    try check(writes == 0, "Sent offline message")
    let failedPoll = pollCount
    try await until("another failed poll") { pollCount > failedPoll }
    try check(display.roster.offlineLastSeen == lastSeen, "Failure moved last update time")
    offline = false
    try await until("same roster returns online") { display.roster.offlineLastSeen == nil && display.message == nil }
    panel.update(members: display.seats, avoiding: nil)
    try check((window.childWindows ?? []).count == 1, "Same roster did not restore live interaction")
    _ = try await display.submit(request)
    try check(writes == 1, "Recovered display still blocks interaction")
    offline = true
    try await until("second outage") { display.roster.offlineLastSeen != nil }
    seats.removeFirst()
    offline = false
    try await until("roster change received on recovery") { display.seats == seats && display.roster.offlineLastSeen == nil }
    closed = true
    try await until("closed room cleared") { display.code == nil && display.seats.isEmpty && display.roster.offlineLastSeen == nil }
    display.entry = code
    closed = false
    display.join()
    try await until("new session ready") { display.code == code && display.seats == seats }
    display.leave()
    try check(display.roster == .init() && display.message == nil, "Leave retained cached room")
    print("PASS observer outage preserves last-confirmed desks and time, disables head interaction, recovers unchanged and changed rosters, and clears closed/left rooms.")
  }

  @MainActor static func exercise() async throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    app.finishLaunching()
    NSWindow.keepFixturesInvisible()
    let host = ClassroomHost(), writer = ClassroomSpeaker()
    let localPanel = ClassroomPanel(), remotePanel = ClassroomPanel()
    host.open(advertise: false)
    let net = URLSession(configuration: .ephemeral)
    defer {
      writer.dismiss(); host.close()
      localPanel.update(members: [], avoiding: nil); remotePanel.update(members: [], avoiding: nil)
      net.invalidateAndCancel()
    }
    try await until("isolated classroom listener") { host.port != nil }
    guard let port = host.port, let code = host.code else { throw Failure("Missing test room") }
    try await displayOutage(code: code)
    let url = URL(string: "http://127.0.0.1:\(port)" + ClassroomRules.shared.path)!
    func rpc(_ req: ClassroomRequest) async throws -> ClassroomResponse {
      var http = URLRequest(url: url)
      http.httpMethod = "POST"; http.httpBody = try JSONEncoder().encode(req)
      http.setValue("application/json", forHTTPHeaderField: "Content-Type")
      let (data, _) = try await net.data(for: http)
      return try JSONDecoder().decode(ClassroomResponse.self, from: data)
    }
    let phoneID = UUID(), token = UUID().uuidString, friend = UUID(), friendCredential = UUID().uuidString
    func phone(_ action: ClassroomAction, sequence: Int = 1) -> ClassroomRequest {
      .init(code: code, memberID: phoneID, credential: token, name: "小米", action: action, sequence: sequence)
    }
    _ = try await rpc(.init(code: code, memberID: friend, credential: friendCredential, name: "阿澄", action: .join, sequence: 1))
    _ = try await rpc(phone(.join))
    let offer = try await rpc(phone(.pairing))
    guard let pin = offer.pairingCode else { throw Failure("The phone was not issued its private PIN") }
    let watch = ClassroomRequest(code: code, memberID: UUID(), credential: "", name: nil, action: .watch, sequence: 0)
    let observer = ClassroomDisplay(send: { request, _ in try await rpc(request) })
    defer { observer.leave() }
    observer.entry = code
    observer.join()
    try await until("independent Mac display received the two phone seats") { observer.seats.map(\.id) == [friend, phoneID] }
    try await displayLifecycleAndClocks(code: code)
    var dropNextAcknowledgement = true
    var sentSequences: [Int] = [], postedBubbleIDs: [UUID] = []
    let senderUpdates = host.$seats.sink { seats in
      writer.reconcile(code: code, seats: seats)
      localPanel.update(members: seats, avoiding: nil)
    }
    defer { senderUpdates.cancel() }
    localPanel.onSeatClick = { seat, anchor in
      writer.edit(seat: seat, code: code, at: anchor) { req in
        let response = try await rpc(req)
        if req.action == .say, let bubble = response.seats.first(where: { $0.id == phoneID })?.bubble, response.error == nil {
          sentSequences.append(req.sequence)
          postedBubbleIDs.append(bubble.id)
          if dropNextAcknowledgement {
            dropNextAcknowledgement = false
            throw URLError(.networkConnectionLost)
          }
        }
        return response
      }
    }
    let source = NSApp.windows.first { $0.title == "StudyBuddy 自習教室" && $0.isVisible }
    guard let source else { throw Failure("Missing source panel") }
    let phoneHeadID = "classroom.head." + phoneID.uuidString
    func open(_ id: UUID? = nil) async throws {
      let headID = "classroom.head." + (id ?? phoneID).uuidString
      guard let head = source.childWindows?.compactMap({ $0.contentView }).first(where: { $0.accessibilityIdentifier() == headID }) else {
        throw Failure("Missing Chihuahua head button")
      }
      try press(head, "Chihuahua head")
      try await until("editor window") { NSApp.windows.contains { $0.title == "吉娃娃留言" && $0.isVisible } }
      try check(writer.seatName == (id == friend ? "阿澄" : "小米"), "Wrong seat opened")
    }
    func editorPress(identifier: String? = nil, title: String? = nil) async throws {
      let key = identifier ?? title!
      // Commit the field update to the enabled SwiftUI button before pressing.
      try await Task.sleep(for: .milliseconds(200))
      try check(pressThroughAccessibility(key), "Cannot press the native editor button: " + key)
    }
    try await open()
    writer.setTargetFollowsFocus(true)
    try check(writer.studyingSeat == nil, "Unpaired desk accepted focus ownership")
    try await enter(pin, id: "classroom.message.pin")
    try await until("PIN entered through secure field") { writer.canPair && writer.pin == pin }
    try await editorPress(identifier: "classroom.message.confirm")
    try await until("PIN authorized in the editor") { writer.paired }
    var heartbeatSeats: [UUID] = []
    func pulse() {
      writer.pulseIfStudying { request in
        heartbeatSeats.append(request.memberID)
        return try await rpc(request)
      }
    }
    pulse()
    await Task.yield()
    try check(writer.studyingSeat == nil && heartbeatSeats.isEmpty, "Messaging PIN alone enabled focus")
    try await editorPress(identifier: "classroom.focus.follow")
    try await until("explicit focus checkbox selected") { writer.targetFollowsFocus }
    try await open(friend)
    let otherOffer = try await rpc(.init(code: code, memberID: friend, credential: friendCredential,
                                        name: nil, action: .pairing, sequence: 1))
    guard let friendPIN = otherOffer.pairingCode else { throw Failure("Missing second desk PIN") }
    try await enter(friendPIN, id: "classroom.message.pin")
    try await editorPress(identifier: "classroom.message.confirm")
    try await until("second desk paired for messages") { writer.paired }
    try check(!writer.targetFollowsFocus && writer.studyingSeat == phoneID, "Pairing a second desk seized focus ownership")
    pulse()
    try await until("focus continues to own desk") { heartbeatSeats == [phoneID] }
    try await open()
    try await editorPress(identifier: "classroom.focus.follow")
    try await until("checkbox disabled focus") { writer.studyingSeat == nil }
    pulse()
    await Task.yield()
    try check(heartbeatSeats == [phoneID], "Opt-out kept sending focus")
    for issue in ["notMember", "invalidRoom", "unauthorized"] {
      try await editorPress(identifier: "classroom.focus.follow")
      try await until("opt-in before testing terminal server response") { writer.targetFollowsFocus }
      writer.pulseIfStudying { req in
        let wire = ClassroomRequest(code: issue == "invalidRoom" ? ClassroomCode.make() : req.code,
          memberID: issue == "notMember" ? UUID() : req.memberID,
          credential: issue == "unauthorized" ? UUID().uuidString : req.credential,
          name: nil, action: .studyPulse, sequence: 0)
        let response = try await rpc(wire)
        try check(response.error == issue, "Unexpected isolated host response")
        return response
      }
      try await until(issue + " stopped focus and cleared this PIN grant") { writer.studyingSeat == nil && !writer.paired }
      try check(host.code == code && host.seats.count == 2, issue + " altered the independent room")
      let renewal = try await rpc(phone(.pairing))
      guard let newPIN = renewal.pairingCode else { throw Failure("Missing replacement PIN") }
      try await enter(newPIN, id: "classroom.message.pin")
      try await editorPress(identifier: "classroom.message.confirm")
      try await until("repaired as messaging-only") { writer.paired && writer.studyingSeat == nil }
    }
    print("PASS focus requires PIN and explicit native checkbox; second messaging pairing preserved original desk; cancellation and missing/closed/unauthorized grants stopped only the stale focus heartbeat.")
    try await editorPress(identifier: "classroom.focus.follow")
    try await until("focus selected before old-host rejection") { writer.targetFollowsFocus }
    var unsupportedPulses = 0
    func oldHostPulse() {
      writer.pulseIfStudying { request in
        unsupportedPulses += 1
        let encoded = try JSONEncoder().encode(request)
        var wire = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        // Exercise the same HTTP parser a host with an older action enum uses.
        wire["action"] = "unsupportedFutureAction"
        var http = URLRequest(url: url)
        http.httpMethod = "POST"
        http.setValue("application/json", forHTTPHeaderField: "Content-Type")
        http.httpBody = try JSONSerialization.data(withJSONObject: wire)
        let (data, response) = try await net.data(for: http)
        try check((response as? HTTPURLResponse)?.statusCode == 400, "Unknown action did not return HTTP 400")
        return try JSONDecoder().decode(ClassroomResponse.self, from: data)
      }
    }
    oldHostPulse()
    try await until("old host only disabled focus following") {
      writer.studyingSeat == nil && writer.targetFocusUnsupported && writer.paired
    }
    writer.setTargetFollowsFocus(true)
    oldHostPulse()
    await Task.yield()
    try check(unsupportedPulses == 1 && writer.studyingSeat == nil, "Unsupported heartbeat was retried")
    try await open(friend)
    try check(writer.paired && !writer.targetFocusUnsupported, "Other desks inherited a stale capability result")
    try await open()
    try check(writer.paired && writer.targetFocusUnsupported, "Reopening erased the existing messaging grant")
    print("PASS legacy invalidRequest disables only the rejected desk's focus heartbeat; original PIN still sends a real message.")
    let cancelled = "這句草稿不送出"
    try await enter(cancelled, id: "classroom.message.text")
    try await until("cancel draft entered") { writer.draft == cancelled }
    try await editorPress(title: "取消")
    try await until("cancel cleared and closed editor") { writer.draft.isEmpty }
    try check(try await rpc(watch).seats.allSatisfy { $0.bubble == nil }, "Cancel sent a message")
    let message = "這題算完了，一起看下一題嗎？📖🐕"
    func sendMessage(expectingLostAcknowledgement: Bool = false) async throws {
      try await open()
      try check(writer.paired, "Reopening a paired seat requested another PIN")
      try await enter(message, id: "classroom.message.text")
      try await until("full CJK and emoji text entered") { writer.draft == message }
      try await editorPress(identifier: "classroom.message.confirm")
      if expectingLostAcknowledgement {
        try await until("failed send offers retry with original draft") { !writer.notice.isEmpty && !writer.working }
        try check(writer.draft == message && writer.canSend, "Lost acknowledgement erased the draft")
        try await editorPress(identifier: "classroom.message.confirm")
      }
      try await until("submit received a reply") { writer.draft.isEmpty }
    }
    try await sendMessage(expectingLostAcknowledgement: true)
    try check(sentSequences.count == 2 && Set(sentSequences).count == 1 && Set(postedBubbleIDs).count == 1,
              "Retry created a second bubble or used a different sequence")
    try await until("other Mac received exact message through its independent connection") { observer.seats.last?.bubble?.text == message }
    let remote = observer.seats
    try check(remote.map(\.id) == [friend,phoneID] && remote[0].bubble == nil && remote[1].bubble?.text == message,
              "The independent Mac transport delivered the wrong text/seat")
    remotePanel.update(members: remote, avoiding: nil)
    guard let window = NSApp.windows.first(where: { $0 !== source && $0.title == "StudyBuddy 自習教室" && $0.isVisible }),
          let view = window.contentView else { throw Failure("Missing independent Mac classroom window") }
    let withBubble = window.frame.size
    let outputIndex = CommandLine.arguments.firstIndex(of: "--snapshot")
    if let outputIndex {
      let output = URL(fileURLWithPath: CommandLine.arguments[outputIndex + 1])
      view.layoutSubtreeIfNeeded()
      guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw Failure("Cannot capture independent classroom view") }
      view.cacheDisplay(in: view.bounds, to: bitmap)
      guard let png = bitmap.representation(using: .png, properties: [:]) else { throw Failure("Cannot encode snapshot") }
      try png.write(to: output)
    }
    // Do not push another roster to this panel. Its own deadline must collapse the visible bubble.
    try await until("independent rendered window collapsed at TTL", seconds: Double(ClassroomRules.shared.bubbleSeconds + 3)) { window.frame.height < withBubble.height }
    try check(try await rpc(watch).seats.allSatisfy { $0.bubble == nil }, "Expired message still present on host")
    try await sendMessage()
    let away = try await rpc(phone(.away, sequence: 2))
    try check(away.seats.last?.isAway == true && away.seats.last?.bubble == nil, "Away did not clear the bubble")
    try await until("away removed the head click target") {
      source.childWindows?.compactMap(\.contentView).contains { $0.accessibilityIdentifier() == phoneHeadID } != true
    }
    try check(NSWorkspace.shared.frontmostApplication?.processIdentifier != ProcessInfo.processInfo.processIdentifier, "Fixture took foreground")
    print("PASS real head AXPress → secure PIN → cancel with no message → reopen, type Chinese + emoji and confirm; independent Mac rendered only the correct seat, expiry removed bubble without another roster update, away removed the head click target.")
    print("PASS production ClassroomDisplay over isolated loopback, clock offset and poll jitter, cancellation after release, original native draft and single bubble after acknowledgement loss.")
  }
}
