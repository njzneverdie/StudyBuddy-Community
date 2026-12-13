import Foundation

enum FocusFace: String { case angry, tired, calm
  var sprite: String {
    switch self { case .angry: return "angry"; case .tired: return "frown"; case .calm: return "idle" }
  }
}

struct PhoneReaction: Codable, Equatable {
  static let identifier = "StudyBuddy.reaction.v1"
  let format: String
  let id: UUID
  let occurred, softens, ends: Date

  init(at date: Date, angrySeconds: TimeInterval, tiredSeconds: TimeInterval) {
    format = Self.identifier
    id = UUID()
    occurred = date
    softens = date.addingTimeInterval(angrySeconds)
    ends = softens.addingTimeInterval(tiredSeconds)
  }
  func face(at date: Date) -> FocusFace {
    guard date >= occurred, date < ends else { return .calm }
    return date < softens ? .angry : .tired
  }
  func checked() throws -> Self {
    guard format == Self.identifier, occurred <= softens, softens <= ends,
          ends.timeIntervalSince(occurred) <= 24 * 60 * 60 else { throw CocoaError(.fileReadCorruptFile) }
    return self
  }
  static func read(_ url: URL) throws -> Self {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    let limit = 4096
    let data = try handle.read(upToCount: limit + 1) ?? Data()
    guard data.count <= limit else { throw CocoaError(.fileReadTooLarge) }
    return try JSONDecoder().decode(Self.self, from: data).checked()
  }
}
