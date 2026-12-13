import SwiftUI

struct TomorrowNoteEditor: View {
  @ObservedObject var buddy: Buddy
  @State private var draft = ""
  @State private var editingID: UUID?
  @State private var saved = false
  @State private var loaded = false

  private func load() {
    let note = buddy.state.tomorrowNote
    editingID = note?.id
    draft = note?.text ?? ""
    saved = note != nil
    loaded = true
  }

  var body: some View {
    let settings = buddy.c.tomorrowNote
    let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    VStack(alignment: .leading, spacing: buddy.c.margin) {
      if let note = buddy.state.tomorrowNote, note.delivered {
        Text(settings.envelope + "  " + settings.deliveryLabel).font(.headline)
        Text(verbatim: note.text).fixedSize(horizontal: false, vertical: true)
        HStack {
          Button(settings.acceptLabel) { buddy.acceptTomorrowNote(note.id) }
            .keyboardShortcut(.defaultAction)
          if !note.deferred {
            Button(settings.deferLabel) { buddy.deferTomorrowNote(note.id) }
          }
        }
      } else {
        Text(settings.envelope + "  " + settings.title).font(.headline)
        Text(settings.guidance).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        TextField(settings.placeholder, text: $draft, axis: .vertical)
          .textFieldStyle(.roundedBorder)
          .onChange(of: draft) { _, new in saved = new == buddy.state.tomorrowNote?.text }
        HStack {
          Text("\(trimmed.count) / \(settings.characterLimit)").font(.caption.monospacedDigit())
          Spacer()
          if saved { Label(settings.savedLabel, systemImage: "checkmark").font(.caption) }
          Button(settings.storeLabel) {
            if buddy.putTomorrowNote(draft, replacing: editingID) { load() }
          }
          .keyboardShortcut(.defaultAction)
          .disabled(!loaded || trimmed.isEmpty || trimmed.count > settings.characterLimit || saved)
        }
      }
    }
    .padding(buddy.c.margin)
    .frame(width: buddy.c.appearance.taskWidth)
    .onAppear(perform: load)
    .onChange(of: buddy.state.tomorrowNote?.id) { _, _ in load() }
    .onChange(of: buddy.state.tomorrowNote?.delivered) { _, _ in load() }
  }
}

struct TomorrowNoteProp: View {
  @ObservedObject var buddy: Buddy
  var body: some View {
    let size = buddy.c.petSize
    if let note = buddy.state.tomorrowNote {
      let mouth = buddy.tomorrowNoteMouthRect
      let style = buddy.c.tomorrowNote
      let nestX = buddy.c.width * buddy.c.benchX
      let nestY = buddy.c.height - size * style.nestY
      ZStack {
        Text(style.nest)
          .font(.system(size: size * style.nestSize))
          .position(x: nestX, y: nestY)
        Text(style.envelope)
          .font(.system(size: size * (note.delivered ? style.mouthSize : style.tuckedSize)))
          .rotationEffect(.degrees(style.tiltDegrees * (note.delivered ? buddy.direction : 1)))
          .position(x: mouth?.midX ?? CGFloat(nestX),
                    y: mouth.map { CGFloat(buddy.c.height) - $0.midY } ?? CGFloat(nestY - size * style.nestY))
      }
      .accessibilityHidden(true)
      .allowsHitTesting(false)
    }
  }
}
