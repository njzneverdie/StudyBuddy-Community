import Foundation

extension Checks {
  static func checkPresenceReporter() async throws {
    let a = "room-a", b = "room-b"
    var calls: [String] = []
    var waits: [CheckedContinuation<Void, Never>] = []
    let reporter = ClassroomPresenceReporter { code in
      calls.append(code)
      await withCheckedContinuation { waits.append($0) }
    }
    func expectCalls(_ expected: [String]) async throws {
      for _ in 0..<50 { await Task.yield() }
      try check(calls == expected, "public roster reads: expected \(expected), got \(calls)")
    }
    var seat = ClassroomSeat(id: UUID(), name: "Reader", isAway: false)
    reporter.update([seat])
    try await expectCalls([])
    reporter.useRoom(a)
    try await expectCalls([a])
    seat.isAway = true
    reporter.update([seat])
    reporter.update([])
    waits.removeFirst().resume()
    try await expectCalls([a, a])
    reporter.useRoom(nil)
    reporter.update([seat])
    reporter.useRoom(b)
    try await expectCalls([a, a, b])
    waits.removeFirst().resume()
    waits.removeFirst().resume()
    seat.name = "New name"
    reporter.update([seat])
    try await expectCalls([a, a, b])
    seat.isAway = false
    reporter.update([seat])
    try await expectCalls([a, a, b, b])
    waits.removeFirst().resume()
    reporter.useRoom(nil)
    print("PASS host roster hints only for enabled rooms, coalesced latest state, away/return and room isolation")
  }
}
