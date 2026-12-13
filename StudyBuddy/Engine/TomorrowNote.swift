import Foundation

struct TomorrowNoteSettings: Codable {
  var characterLimit: Int
  var mouthX, mouthY, mouthSize, nestY, nestSize, tuckedSize, tiltDegrees: Double
  var closeLabel, dragHint: String
  var envelope, nest, title, placeholder, guidance: String
  var storeLabel, savedLabel, acceptLabel, deferLabel, deliveryLabel, journalEntry: String

  var valid: Bool {
    characterLimit > 0 && [mouthX, mouthY, mouthSize, nestY, nestSize, tuckedSize].allSatisfy { $0 > 0 && $0 <= 1 }
      && tiltDegrees.isFinite && [closeLabel, dragHint, envelope, nest, title, placeholder, guidance, storeLabel, savedLabel,
                           acceptLabel, deferLabel, deliveryLabel, journalEntry].allSatisfy { !$0.isEmpty }
  }
}

struct TomorrowNote: Codable, Equatable, Identifiable {
  let id: UUID
  var text: String
  var dueDay: Int
  var delivered = false
  var deferred = false
  var receiptClosed: Bool?

  static func nextDay(after now: Date, calendar: Calendar) -> Int? {
    calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))
      .map { RecapCalendar.key($0, calendar) }
  }
}

extension Buddy {
  var tomorrowNoteMouthRect: CGRect? {
    guard state.tomorrowNote?.delivered == true else { return nil }
    let style = c.tomorrowNote, size = c.petSize, width = size * style.mouthSize
    return CGRect(x: x + direction * size * style.mouthX - width / 2,
                  y: size * style.mouthY - width / 2, width: width, height: width)
  }

  @discardableResult
  func putTomorrowNote(_ text: String, replacing expectedID: UUID?, at now: Date = Date(),
                       calendar: Calendar = RecapCalendar.local) -> Bool {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.count <= c.tomorrowNote.characterLimit,
          state.tomorrowNote?.id == expectedID, state.tomorrowNote?.delivered != true else { return false }
    if var old = state.tomorrowNote {
      old.text = trimmed
      state.tomorrowNote = old
    } else {
      guard let day = TomorrowNote.nextDay(after: now, calendar: calendar) else { return false }
      state.tomorrowNote = TomorrowNote(id: UUID(), text: trimmed, dueDay: day)
    }
    persist()
    return true
  }

  func updateTomorrowNote(focusing: Bool, at now: Date = Date(), calendar: Calendar = RecapCalendar.local) {
    defer { tomorrowNoteWasFocusing = focusing }
    guard focusing, !tomorrowNoteWasFocusing, var note = state.tomorrowNote, !note.delivered,
          RecapCalendar.key(now, calendar) >= note.dueDay else { return }
    note.delivered = true
    state.tomorrowNote = note
    persist()
  }

  func closeTomorrowNoteReceipt(_ id: UUID) {
    guard var note = state.tomorrowNote, note.id == id, note.delivered, note.receiptClosed != true else { return }
    note.receiptClosed = true
    state.tomorrowNote = note
    persist()
  }

  @discardableResult
  func acceptTomorrowNote(_ id: UUID, at now: Date = Date()) -> Bool {
    guard let note = state.tomorrowNote, note.id == id, note.delivered else { return false }
    state.tomorrowNote = nil
    record(c.tomorrowNote.envelope, c.tomorrowNote.journalEntry, at: now)
    persist()
    return true
  }

  @discardableResult
  func deferTomorrowNote(_ id: UUID, at now: Date = Date(), calendar: Calendar = RecapCalendar.local) -> Bool {
    guard var note = state.tomorrowNote, note.id == id, note.delivered, !note.deferred,
          let day = TomorrowNote.nextDay(after: now, calendar: calendar) else { return false }
    note.receiptClosed = nil
    note.deferred = true
    note.delivered = false
    note.dueDay = day
    state.tomorrowNote = note
    persist()
    return true
  }
}
