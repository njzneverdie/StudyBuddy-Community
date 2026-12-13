import Foundation

@main struct Checks {
  @MainActor static func main() async throws {
    defer { PhoneStore.defaults.removePersistentDomain(forName: PhoneStore.suite) }
    let mine = UUID(), peer = UUID(), away = UUID()
    let now = Date()
    let roomA = ClassroomAddress(input: ClassroomCode.make())!
    let roomB = ClassroomAddress(input: "other-room/" + roomA.code)!
    let seats = [ClassroomSeat(id: mine, name: "me", isAway: false),
                 ClassroomSeat(id: peer, name: "peer", isAway: false),
                 ClassroomSeat(id: away, name: "away", isAway: true)]
    func seed(_ address: ClassroomAddress = roomA, _ id: UUID = mine) {
      ClassroomWidgetStore.update(address: address, memberID: id, seats: seats, at: now)
    }
    func count(_ entry: ClassroomWidgetEntry) -> Int? {
      entry.memberID.flatMap { entry.roster?.studyingPeers(excluding: $0) }
    }
    func start() async -> Task<ClassroomWidgetEntry, Never> {
      ClassroomTransport.request = nil
      let task = Task { await ClassroomWidgetProvider.testedRefresh() }
      for _ in 0..<10000 {
        if ClassroomTransport.waiting != nil { return task }
        await Task.yield()
      }
      fatalError("refresh never reached isolated transport")
    }
    func reply(_ seats: [ClassroomSeat] = [], error: String? = nil) {
      let pending = ClassroomTransport.waiting!
      ClassroomTransport.waiting = nil
      pending.resume(returning: .init(seats: seats, error: error))
    }
    func startShortcut() async -> Task<ClassroomWidgetStore.RefreshResult, Never> {
      ClassroomTransport.request = nil
      let task = Task { await ClassroomWidgetStore.refresh(fromShortcut: true) }
      for _ in 0..<10000 {
        if ClassroomTransport.waiting != nil { return task }
        await Task.yield()
      }
      fatalError("shortcut never reached isolated transport")
    }
    let withoutRoom = await ClassroomWidgetStore.refresh(fromShortcut: true)
    precondition(withoutRoom == .noRoom && ClassroomTransport.request == nil)
    seed()
    precondition(count(.local(at: now)) == 1)
    let boundary = now.addingTimeInterval(Double(ClassroomRules.shared.awayAfterSeconds))
    precondition(ClassroomWidgetEntry.local(at: boundary).status == .stale)
    precondition(count(.local(at: boundary, offline: true)) == 1)
    precondition(ClassroomWidgetEntry.local(at: now.addingTimeInterval(-1)).status == .stale)
    print("PASS self/away excluded; stale boundary and future timestamp retain last count")

    var task = await start()
    precondition(ClassroomTransport.request?.action == .watch)
    precondition(ClassroomTransport.request?.memberID != mine)
    precondition(ClassroomTransport.request?.credential == "")
    reply([seats[0], seats[2]])
    var entry = await task.value
    precondition(entry.status == .recent && count(entry) == 0)
    print("PASS event reload observes a changed roster immediately after foreground data without taking a seat")
    task = await start()
    reply(seats)
    _ = await task.value
    task = await start()
    let pending = ClassroomTransport.waiting!
    ClassroomTransport.waiting = nil
    pending.resume(throwing: URLError(.notConnectedToInternet))
    entry = await task.value
    precondition(entry.status == .offline && count(entry) == 1)
    print("PASS disconnected refresh retains last peer count with offline status")

    task = await start()
    ClassroomWidgetStore.clear()
    reply(seats)
    entry = await task.value
    precondition(entry.status == .idle && ClassroomWidgetStore.room == nil)
    print("PASS delayed success cannot restore permanently left membership")

    seed()
    let old = ClassroomWidgetStore.room!
    task = await start()
    seed(roomB)
    reply([], error: "invalidRoom")
    entry = await task.value
    precondition(entry.status == .recent && count(entry) == 1)
    precondition(ClassroomWidgetStore.room?.address == roomB)
    ClassroomWidgetStore.saveObservation(.init(generation: old.roster.generation, desks: [], updatedAt: now.addingTimeInterval(100)))
    precondition(count(.local(at: now)) == 1)
    print("PASS delayed room closure and observation cannot overwrite switched room")

    task = await start()
    ClassroomWidgetStore.clear()
    seed(roomB)
    reply([])
    entry = await task.value
    precondition(count(entry) == 1)
    print("PASS leave/rejoin same room rejects delayed empty roster")

    task = await start()
    reply([seats[0], seats[2]])
    entry = await task.value
    precondition(entry.status == .recent && count(entry) == 0)
    task = await start()
    let failure = ClassroomTransport.waiting!
    ClassroomTransport.waiting = nil
    failure.resume(throwing: URLError(.timedOut))
    entry = await task.value
    precondition(entry.status == .offline && count(entry) == 0)
    print("PASS offline uses latest widget observation, including zero peers")

    // Older protocol seats omit optional bubble/profile; older widget desks omit look.
    let legacy = Data("{\"id\":\"\(peer)\",\"name\":\"legacy\",\"isAway\":false}".utf8)
    let seat = try JSONDecoder().decode(ClassroomSeat.self, from: legacy)
    let desk = try JSONDecoder().decode(ClassroomWidgetDesk.self, from: legacy)
    precondition(seat.profile == nil && desk.look == nil)
    let record = ClassroomWidgetStore.room!
    let observed = ClassroomWidgetRoster(generation: record.roster.generation, desks: [desk], updatedAt: Date().addingTimeInterval(1))
    ClassroomWidgetStore.saveObservation(observed)
    precondition(count(.local()) == 1)
    ClassroomWidgetStore.saveObservation(.init(generation: observed.generation, desks: [], updatedAt: observed.updatedAt.addingTimeInterval(-1)))
    precondition(count(.local()) == 1)
    print("PASS legacy seats/desks decode; older observation cannot roll back roster")
    ClassroomWidgetStore.clear()

    seed()
    let original = ClassroomWidgetStore.room!.roster
    let previous = now.addingTimeInterval(2)
    let confirmed = now.addingTimeInterval(3)
    ClassroomWidgetStore.saveObservation(.init(generation: original.generation, desks: [],
                                                updatedAt: previous))
    precondition(count(.local(at: previous)) == 0)
    ClassroomWidgetStore.update(address: roomA, memberID: mine, seats: seats, at: confirmed)
    precondition(count(.local(at: confirmed)) == 1, "A foreground confirmation must supersede a different widget reading")
    ClassroomWidgetStore.saveObservation(.init(generation: original.generation, desks: original.desks,
                                                updatedAt: confirmed.addingTimeInterval(1), closed: true))
    precondition(ClassroomWidgetEntry.local(at: confirmed.addingTimeInterval(1)).status == .closed)
    ClassroomWidgetStore.update(address: roomA, memberID: mine, seats: seats, at: confirmed.addingTimeInterval(2))
    precondition(ClassroomWidgetEntry.local(at: confirmed.addingTimeInterval(2)).status == .recent)
    print("PASS a fresh app confirmation supersedes a different or closed widget reading")
    ClassroomWidgetStore.clear()
    seed()
    TestWidgetCenter.reloads = []
    let sameNamePeer = ClassroomSeat(id: UUID(), name: seats[1].name, isAway: false)
    let sameNames = [seats[0], seats[1], sameNamePeer]
    var shortcut = await startShortcut()
    precondition(ClassroomTransport.request?.action == .watch && ClassroomTransport.request?.credential == "")
    reply(sameNames)
    var result = await shortcut.value
    precondition(result == .confirmed && count(.local()) == 2)
    let bothKinds = [ClassroomWidgetStore.kind, PhoneStore.widget]
    precondition(TestWidgetCenter.reloads == bothKinds)
    let firstObservedAt = ClassroomWidgetEntry.local().roster!.updatedAt
    shortcut = await startShortcut()
    reply(sameNames)
    result = await shortcut.value
    precondition(result == .confirmed && TestWidgetCenter.reloads == bothKinds + bothKinds)
    let repeatedObservedAt = ClassroomWidgetEntry.local().roster!.updatedAt
    precondition(repeatedObservedAt > firstObservedAt)
    let oldDeadline = firstObservedAt.addingTimeInterval(Double(ClassroomRules.shared.awayAfterSeconds))
    precondition(ClassroomWidgetEntry.local(at: oldDeadline).status == .recent)

    TestWidgetCenter.reloads = []
    task = await start()
    reply(sameNames)
    entry = await task.value
    precondition(count(entry) == 2 && TestWidgetCenter.reloads.isEmpty, "Timeline reads must not request another timeline")
    shortcut = await startShortcut()
    reply([seats[0], seats[1], ClassroomSeat(id: sameNamePeer.id, name: sameNamePeer.name, isAway: true)])
    result = await shortcut.value
    precondition(result == .confirmed && count(.local()) == 1 && TestWidgetCenter.reloads == bothKinds)
    shortcut = await startShortcut()
    reply(error: "unavailable")
    result = await shortcut.value
    precondition(result == .offline && count(.local()) == 1 && TestWidgetCenter.reloads == bothKinds)
    shortcut = await startShortcut()
    seed(roomB)
    reply(error: "invalidRoom")
    result = await shortcut.value
    precondition(result == .superseded && ClassroomWidgetStore.room?.address == roomB)
    shortcut = await startShortcut()
    ClassroomWidgetStore.clear()
    reply(sameNames)
    result = await shortcut.value
    precondition(result == .superseded && ClassroomWidgetStore.room == nil)
    print("PASS shortcut watches without credentials, requests both widget reloads for fresh unchanged and changed rosters, extends the stale deadline, and handles same names, no room, network loss, room switch, and leave without a timeline loop")
    ClassroomWidgetStore.clear()
  }
}
