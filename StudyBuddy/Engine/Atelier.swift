import Foundation

enum PaintingMotif: String, Codable { case rabbit, cat, duck }

struct PawStudioSettings: Codable {
  struct Pigment: Codable, Identifiable, Equatable {
    let id, name, hex: String
  }
  let colors: [Pigment]
  let soakSeconds, faintOpacity, printWidthFraction, wipeTravelFraction: Double
  let wipePasses: Int

  var valid: Bool {
    colors.count == 3 && Set(colors.map(\.id)).count == colors.count &&
      colors.allSatisfy { !$0.id.isEmpty && !$0.name.isEmpty && Self.validHex($0.hex) } &&
      soakSeconds.isFinite && soakSeconds > 0 && faintOpacity > 0 && faintOpacity < 1 &&
      (0...1).contains(printWidthFraction) && printWidthFraction > 0 &&
      (0...1).contains(wipeTravelFraction) && wipeTravelFraction > 0 && wipePasses > 0
  }
  static func validHex(_ hex: String) -> Bool {
    hex.utf8.count == 6 && hex.utf8.allSatisfy {
      (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
    }
  }
  func opacity(forHold seconds: TimeInterval) -> Double {
    guard seconds.isFinite else { return faintOpacity }
    return faintOpacity + (1 - faintOpacity) * min(1, max(0, seconds / soakSeconds))
  }
}

struct PaintingPawPrint: Codable, Equatable {
  let x, y, opacity, widthFraction: Double
  let hex: String
}

struct AtelierSettings: Codable {
  struct Motif: Codable {
    let kind: PaintingMotif
    let title, symbol: String
  }
  let motifs: [Motif]
  let brushSeconds, giftSeconds: TimeInterval
  let freeSessionTitle: String
  let pawStudio: PawStudioSettings
  var valid: Bool {
    !motifs.isEmpty && motifs.allSatisfy { !$0.title.isEmpty && !$0.symbol.isEmpty }
      && brushSeconds > 0 && giftSeconds > 0 && !freeSessionTitle.isEmpty && pawStudio.valid
  }
}

struct SessionPainting: Codable, Identifiable, Equatable {
  let id: UUID
  let kind: PaintingMotif
  let title, symbol: String
  let pigmentSeed: UInt32
  var finishedAt: Date?
  var pawPrint: PaintingPawPrint?
}

extension Buddy {
  func newPainting() -> SessionPainting? {
    let options = c.atelier.motifs.filter { $0.kind != state.paintingAlbum?.last?.kind }
    guard let motif = (options.isEmpty ? c.atelier.motifs : options).randomElement() else { return nil }
    return SessionPainting(id: UUID(), kind: motif.kind, title: motif.title, symbol: motif.symbol,
                           pigmentSeed: .random(in: .min ... .max))
  }

  func deliverPainting(for session: PlannedSession, at now: Date = Date()) {
    guard var work = session.painting, !(state.paintingAlbum ?? []).contains(where: { $0.id == work.id }) else { return }
    work.finishedAt = now
    state.paintingAlbum = (state.paintingAlbum ?? []) + [work]
    state.unwrappedPainting = work.id
    // The session finish callback saves both the closure and the gift together.
  }

  var latestGift: SessionPainting? {
    guard let id = state.unwrappedPainting else { return nil }
    return state.paintingAlbum?.last(where: { $0.id == id })
  }

  func takePainting(_ id: UUID) {
    guard state.unwrappedPainting == id else { return }
    state.unwrappedPainting = nil
    persist()
  }

  @discardableResult
  func stampPainting(_ id: UUID, at point: CGPoint, pigment: PawStudioSettings.Pigment, opacity: Double) -> Bool {
    let studio = c.atelier.pawStudio
    guard (0...1).contains(point.x), (0...1).contains(point.y),
          (studio.faintOpacity...1).contains(opacity), studio.colors.contains(pigment),
          let index = state.paintingAlbum?.firstIndex(where: { $0.id == id && $0.finishedAt != nil }) else { return false }
    let mark = PaintingPawPrint(x: point.x, y: point.y, opacity: opacity,
                                widthFraction: studio.printWidthFraction, hex: pigment.hex)
    let previous = state.paintingAlbum?[index].pawPrint
    if previous == mark { return true }
    state.paintingAlbum?[index].pawPrint = mark
    do {
      try writeCheckpoint()
    } catch {
      state.paintingAlbum?[index].pawPrint = previous
      return false
    }
    return true
  }
}
