import Foundation
import Combine

// A second Mac follows the roster without creating an extra desk.
@MainActor
final class ClassroomDisplay: ObservableObject {
  @Published var entry = ""
  @Published private(set) var code: String?
  struct Roster: Equatable {
    var seats: [ClassroomSeat] = []
    // Set only while the displayed roster is a cached observation.
    var offlineLastSeen: Date?
  }

  @Published private(set) var roster = Roster()
  var seats: [ClassroomSeat] { roster.seats }
  private var lastReceivedAt: Date?
  @Published private(set) var message: String?
  @Published private(set) var connecting = false
  private var updates: Task<Void, Never>?
  private var generation = UUID()
  private(set) var address: ClassroomAddress?
  private let identifier = UUID()
  typealias Send = @MainActor (ClassroomRequest, ClassroomAddress) async throws -> ClassroomResponse
  private let send: Send

  init(send: Send? = nil) {
    if let send { self.send = send }
    else {
      let transport = ClassroomTransport()
      self.send = { request, address in try await transport.send(request, to: address) }
    }
  }

  deinit { updates?.cancel() }

  // Translate clocks at receipt. A repeated snapshot of the same immutable bubble must keep the
  // original local deadline even if this poll arrived a little later through a busier network.
  static func projectedSeats(in reply: ClassroomResponse, previous: [ClassroomSeat], receivedAt: Date = Date()) -> [ClassroomSeat] {
    let known = Dictionary(previous.compactMap { seat in seat.bubble.map { (seat.id, $0) } },
                           uniquingKeysWith: { first, _ in first })
    return reply.withLocalDeadlines(receivedAt: receivedAt).seats.map { seat in
      guard let next = seat.bubble, let old = known[seat.id], old.id == next.id else { return seat }
      var stable = seat
      stable.bubble = old
      return stable
    }
  }

  func join() {
    guard code == nil, !connecting else { return }
    guard let address = ClassroomAddress(input: entry) else {
      message = "請輸入完整房間碼。"
      return
    }
    leave()
    let token = generation
    connecting = true
    let query = ClassroomRequest(code: address.code, memberID: identifier, credential: "",
                                 name: nil, action: .watch, sequence: 0)
    let send = self.send
    updates = Task { [weak self] in
      while !Task.isCancelled {
        do {
          let reply = try await send(query, address)
          guard let self, token == generation else { return }
          if reply.error == "temporarilyUnavailable" { throw URLError(.cannotConnectToHost) }
          if let error = reply.error {
            leave()
            message = error == "invalidRoom" ? "找不到這間教室，請確認房間碼或向房主取得新碼。" : "暫時無法顯示這間教室。"
            return
          }
          self.address = address
          if code != address.code { code = address.code }
          let now = Date()
          lastReceivedAt = now
          let next = Roster(seats: Self.projectedSeats(in: reply, previous: seats, receivedAt: now))
          if roster != next { roster = next }
          connecting = false; message = nil
        } catch {
          guard let self, token == generation else { return }
          if code == nil { connecting = false; message = "無法連上教室。請確認房主已開房、網路與房間碼後再試。"; return }
          if roster.offlineLastSeen == nil { roster.offlineLastSeen = lastReceivedAt }
          message = "連線中斷，正在重新連線。"
        }
        do { try await Task.sleep(for: .seconds(ClassroomRules.shared.displayRefreshSeconds)) } catch { return }
      }
    }
  }

  func submit(_ request: ClassroomRequest) async throws -> ClassroomResponse {
    guard roster.offlineLastSeen == nil, let address, address.code == request.code else { throw URLError(.notConnectedToInternet) }
    let response = try await send(request, address)
    return response.withLocalDeadlines()
  }

  func leave() {
    generation = UUID()
    updates?.cancel(); updates = nil
    address = nil; code = nil; lastReceivedAt = nil; roster = Roster(); connecting = false; message = nil
  }
}
