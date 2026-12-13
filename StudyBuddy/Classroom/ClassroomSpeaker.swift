import AppKit
import SwiftUI

// Credentials last for this visit to the room. The phone authorizes a particular desk.
@MainActor
final class ClassroomSpeaker: NSObject, ObservableObject, NSWindowDelegate {
  typealias Submit = @MainActor (ClassroomRequest) async throws -> ClassroomResponse

  @Published private(set) var seatName = ""
  @Published private(set) var paired = false
  @Published private(set) var working = false
  @Published private(set) var notice = ""
  @Published var pin = ""
  @Published var draft = ""
  private struct Author {
    let token: String
    var verified = false
    var focusUnsupported = false
    var sequence = 0
    var pendingText: String?
  }

  private var authors: [UUID: Author] = [:]
  private var roomKey: String?
  @Published private(set) var studyingSeat: UUID?
  private var pulse: Task<Void, Never>?
  private var pulseGeneration = UUID()
  private var nextPulse = ContinuousClock.now
  private var target: UUID?
  private var submit: Submit?
  private var editor: NSPanel?
  private var editing = UUID()

  func reconcile(code: String?, seats: [ClassroomSeat]) {
    if code != roomKey {
      dismiss()
      authors = [:]
      selectStudySeat(nil)
      roomKey = code
    }
    let ids = Set(seats.map(\.id))
    authors = authors.filter { ids.contains($0.key) }
    if let studyingSeat, !ids.contains(studyingSeat) { selectStudySeat(nil) }
    if let target, !seats.contains(where: { $0.id == target && !$0.isAway }) { dismiss() }
  }

  var targetFollowsFocus: Bool { target != nil && studyingSeat == target }

  var targetFocusUnsupported: Bool {
    guard let target else { return false }
    return authors[target]?.focusUnsupported == true
  }

  func setTargetFollowsFocus(_ enabled: Bool) {
    guard let target, paired, authors[target]?.verified == true else { return }
    if enabled {
      guard !targetFocusUnsupported else { return }
      selectStudySeat(target)
    }
    else if studyingSeat == target { selectStudySeat(nil) }
  }

  private func selectStudySeat(_ id: UUID?) {
    guard studyingSeat != id else { return }
    pulseGeneration = UUID()
    pulse?.cancel()
    pulse = nil
    nextPulse = .now
    studyingSeat = id
  }

  private func invalidateAuthorization(for id: UUID) {
    authors[id]?.verified = false
    if studyingSeat == id { selectStudySeat(nil) }
    if target == id { paired = false; pin = "" }
  }

  // PIN pairing permits messages. Only a separately selected desk receives study heartbeats.
  func pulseIfStudying(send: @escaping Submit) {
    let now = ContinuousClock.now
    guard pulse == nil, now >= nextPulse, let id = studyingSeat, let code = roomKey,
          let author = authors[id], author.verified else { return }
    nextPulse = now.advanced(by: .seconds(ClassroomRules.shared.heartbeatSeconds))
    let request = ClassroomRequest(code: code, memberID: id, credential: author.token,
                                   name: nil, action: .studyPulse, sequence: 0)
    let generation = pulseGeneration
    pulse = Task { [weak self] in
      guard !Task.isCancelled else { return }
      let result = try? await send(request)
      guard let self, self.pulseGeneration == generation, self.roomKey == code,
            self.authors[id]?.token == author.token else { return }
      self.pulse = nil
      switch result?.error {
      case "invalidRequest":
        // Older hosts reject unknown actions. The messaging grant remains valid.
        self.authors[id]?.focusUnsupported = true
        self.selectStudySeat(nil)
      case "unauthorized", "notMember", "invalidRoom":
        self.invalidateAuthorization(for: id)
        if self.target == id { self.notice = "座位配對已失效，請回到自己的手機確認或重新配對。" }
      default: break
      }
    }
  }

  func edit(seat: ClassroomSeat, code: String, at anchor: NSRect, submit: @escaping Submit) {
    guard !seat.isAway else { return }
    if roomKey != code { dismiss(); authors = [:]; selectStudySeat(nil); roomKey = code }
    if seat.id == target, editor?.isVisible == true {
      editor?.makeKeyAndOrderFront(nil)
      return
    }
    dismiss()
    target = seat.id
    self.submit = submit
    if authors[seat.id] == nil {
      authors[seat.id] = Author(token: UUID().uuidString + UUID().uuidString)
    }
    seatName = seat.name
    paired = authors[seat.id]?.verified == true
    let panel = NSPanel(contentRect: .zero, styleMask: [.titled, .closable, .utilityWindow],
                        backing: .buffered, defer: false)
    panel.title = "吉娃娃留言"
    panel.isReleasedWhenClosed = false
    panel.hidesOnDeactivate = false
    panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    panel.level = .floating
    panel.delegate = self
    let content = NSHostingController(rootView: ClassroomMessageEditor(speaker: self))
    panel.contentViewController = content
    panel.setContentSize(content.view.fittingSize)
    if let screen = NSScreen.screens.first(where: { $0.frame.intersects(anchor) }) ?? NSScreen.main {
      let area = screen.visibleFrame.insetBy(dx: 8, dy: 8), size = panel.frame.size
      let x = max(area.minX, min(anchor.midX-size.width/2, area.maxX-size.width))
      let y = max(area.minY, min(anchor.maxY+8, area.maxY-size.height))
      panel.setFrameOrigin(NSPoint(x: x, y: y))
    }
    editor = panel
    NSApp.activate(ignoringOtherApps: true)
    panel.makeKeyAndOrderFront(nil)
  }

  var canPair: Bool {
    pin.utf8.count == ClassroomRules.shared.pairingLength && pin.utf8.allSatisfy { (48...57).contains($0) }
  }

  var canSend: Bool {
    let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    return !text.isEmpty && text.count <= ClassroomRules.shared.messageLength
      && !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
  }

  func confirm() {
    guard !working, let code = roomKey, let id = target, var author = authors[id], let submit else { return }
    let isPair = !author.verified
    guard isPair ? canPair : canSend else { return }
    let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    // A lost acknowledgement can be retried without posting the same message twice.
    if !isPair && text != author.pendingText {
      author.sequence += 1
      author.pendingText = text
      authors[id] = author
    }
    var req = ClassroomRequest(code: code, memberID: id, credential: author.token, name: nil,
                               action: isPair ? .claimSpeaker : .say, sequence: author.sequence)
    if isPair { req.pairingCode = pin } else { req.text = text }
    let token = editing
    working = true
    notice = ""
    Task { [weak self] in
      do {
        let reply = try await submit(req)
        guard let self, editing == token, authors[id]?.token == author.token else { return }
        working = false
        switch reply.error {
        case nil:
          if isPair {
            authors[id]?.verified = true
            paired = true; pin = ""; notice = ""
          } else {
            authors[id]?.pendingText = nil
            dismiss()
          }
        case "invalidPairing", "unauthorized":
          invalidateAuthorization(for: id)
          notice = "配對碼無效或已過期。請回到這張桌子所屬的手機，重新取得配對碼。"
        case "tooFast": notice = "剛才的操作太密集，稍候再試。"
        case "away": notice = "請先在手機回到座位。"
        case "notMember", "invalidRoom":
          invalidateAuthorization(for: id)
          notice = "這個座位已經離開教室。"
        default: notice = "尚未送出，請檢查內容後重試。"
        }
      } catch {
        guard let self, editing == token else { return }
        working = false
        notice = "尚未收到教室確認。你可以再按一次重試。"
      }
    }
  }

  fileprivate func resizeEditor() {
    guard let panel = editor, let content = panel.contentView else { return }
    let size = content.fittingSize
    guard size.width > 0, size.height > 0, content.bounds.size != size else { return }
    let previous = panel.frame
    panel.setContentSize(size)
    if let area = panel.screen?.visibleFrame {
      let frame = panel.frame
      panel.setFrameOrigin(NSPoint(x: max(area.minX, min(previous.minX, area.maxX - frame.width)),
                                   y: max(area.minY, min(previous.maxY, area.maxY) - frame.height)))
    }
  }

  func dismiss() {
    let panel = editor
    editor = nil; panel?.delegate = nil; panel?.close()
    editing = UUID(); target = nil; submit = nil
    draft = ""; pin = ""; notice = ""; paired = false; working = false
  }

  func windowWillClose(_ notification: Notification) {
    guard let panel = notification.object as? NSPanel, panel === editor else { return }
    editor = nil
    dismiss()
  }
}

private struct ClassroomMessageEditor: View {
  @ObservedObject var speaker: ClassroomSpeaker
  @FocusState private var focused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(speaker.seatName + "的課桌").font(.headline).lineLimit(1)
      if speaker.paired {
        Toggle("這是我的座位，跟隨這台 Mac 的專注", isOn:
          Binding(get: { speaker.targetFollowsFocus }, set: speaker.setTargetFollowsFocus))
          .toggleStyle(.checkbox)
          .disabled(speaker.targetFocusUnsupported)
          .accessibilityIdentifier("classroom.focus.follow")
        if speaker.targetFocusUnsupported {
          Text("請房主更新 Mac 上的 StudyBuddy，即可使用專注跟隨。")
            .font(.caption).foregroundStyle(.secondary)
        }
        TextField("想跟同學說什麼？", text: $speaker.draft)
          .textFieldStyle(.roundedBorder).focused($focused)
          .accessibilityIdentifier("classroom.message.text")
          .onSubmit { if speaker.canSend { speaker.confirm() } }
        Text("全教室可見 · " + String(speaker.draft.count) + "／" + String(ClassroomRules.shared.messageLength))
          .font(.caption).foregroundStyle(.secondary)
      } else {
        Text("在自己的手機打開「多人教室」，取得 Mac 留言配對碼。").font(.callout)
        SecureField("手機上的配對碼", text: $speaker.pin)
          .textFieldStyle(.roundedBorder).focused($focused)
          .accessibilityIdentifier("classroom.message.pin")
          .onSubmit { if speaker.canPair { speaker.confirm() } }
      }
      if !speaker.notice.isEmpty { Text(speaker.notice).font(.callout).foregroundStyle(.secondary) }
      HStack {
        Spacer()
        Button("取消") { speaker.dismiss() }.keyboardShortcut(.cancelAction)
        Button(speaker.paired ? "送出留言" : "配對這張桌子") { speaker.confirm() }
          .buttonStyle(.borderedProminent)
          .disabled(speaker.working || !(speaker.paired ? speaker.canSend : speaker.canPair))
          .accessibilityIdentifier("classroom.message.confirm")
      }
    }
    .padding(16).frame(width: 320).fixedSize(horizontal: false, vertical: true)
    .onAppear { focused = true }
    .onChange(of: speaker.paired) { _, _ in focused = true; DispatchQueue.main.async { speaker.resizeEditor() } }
    .onChange(of: speaker.targetFocusUnsupported) { _, _ in DispatchQueue.main.async { speaker.resizeEditor() } }
    .onChange(of: speaker.notice) { _, _ in DispatchQueue.main.async { speaker.resizeEditor() } }
  }
}
