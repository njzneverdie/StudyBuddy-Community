import Foundation

// Isolated adapters: no app group, keychain, network, simulator, or live membership.
enum PhoneStore {
  static let suite = "local.studybuddy.widget-state." + UUID().uuidString
  static let defaults = UserDefaults(suiteName: suite)!
  static let widget = "StateTest"
  static func put(_ data: Data?, for key: String) throws { defaults.set(data, forKey: key) }
}
struct PhoneRules {
  static let shared = Self()
  let classroomWidgetRefreshMinutes = 5
}
extension ClassroomWidgetEntry {
  static var example: Self { .init(date: Date(), memberID: nil, roster: nil, status: .idle) }
}
@MainActor final class ClassroomTransport {
  static var waiting: CheckedContinuation<ClassroomResponse, Error>?
  static var request: ClassroomRequest?
  func send(_ request: ClassroomRequest, to room: ClassroomAddress) async throws -> ClassroomResponse {
    Self.request = request
    return try await withCheckedThrowingContinuation { Self.waiting = $0 }
  }
}

struct TestWidgetCenter {
  static let shared = Self()
  static var reloads: [String] = []
  func reloadTimelines(ofKind: String) { Self.reloads.append(ofKind) }
}
