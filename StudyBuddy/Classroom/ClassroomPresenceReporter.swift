import Foundation

/// Lets the directory observe Mac-side changes such as an expired seat's heartbeat.
/// The directory reads the authoritative roster itself. No names or credentials are uploaded here.
@MainActor
final class ClassroomPresenceReporter {
  private struct Desk: Equatable {
    let id: UUID
    let isAway: Bool
  }

  private let observe: (String) async -> Void
  private var room: String?
  private var desks: [Desk] = []
  private var pending = false
  private var task: Task<Void, Never>?
  private var generation = UUID()

  init(observe: @escaping (String) async -> Void) {
    self.observe = observe
  }

  func useRoom(_ code: String?) {
    guard code != room else { return }
    task?.cancel()
    task = nil
    generation = UUID()
    room = code
    pending = false
    if code != nil { schedule() }
  }

  func update(_ seats: [ClassroomSeat]) {
    let current = seats.map { Desk(id: $0.id, isAway: $0.isAway) }
    guard desks != current else { return }
    desks = current
    schedule()
  }

  private func schedule() {
    guard let room else { return }
    pending = true
    guard task == nil else { return }
    let generation = self.generation
    task = Task { [weak self] in
      guard let self else { return }
      while self.generation == generation, pending, !Task.isCancelled {
        pending = false
        await observe(room)
      }
      if self.generation == generation { task = nil }
    }
  }
}
