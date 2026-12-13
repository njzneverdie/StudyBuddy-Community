import AppKit

// Track the drag inside this window. A private note never goes on a drag pasteboard.
private final class PaperButton: NSButton {
  weak var nest: NSButton?
  var postpone: (() -> Void)?
  private var pressedAt: NSPoint?
  private var dragging = false
  var dragThreshold: CGFloat = 0

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func mouseDown(with event: NSEvent) {
    pressedAt = event.locationInWindow
    dragging = false
    highlight(true)
  }

  override func mouseDragged(with event: NSEvent) {
    guard let start = pressedAt else { return }
    let point = event.locationInWindow
    dragging = dragging || hypot(point.x - start.x, point.y - start.y) >= dragThreshold
    if let nest { nest.highlight(dragging && nest.bounds.contains(nest.convert(point, from: nil))) }
  }

  override func mouseUp(with event: NSEvent) {
    guard pressedAt != nil else { return }
    pressedAt = nil
    highlight(false)
    nest?.highlight(false)
    let point = event.locationInWindow
    if dragging {
      if let nest, nest.bounds.contains(nest.convert(point, from: nil)) { postpone?() }
    } else if bounds.contains(convert(point, from: nil)) { performClick(nil) }
  }
}

private final class NoteCardButton: NSButton {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class TomorrowNoteCard: NSVisualEffectView {
  private let accept, postpone, dismiss: () -> Void

  init(note: TomorrowNote, config: Config, width: CGFloat, accept: @escaping () -> Void,
       postpone: @escaping () -> Void, dismiss: @escaping () -> Void) {
    self.accept = accept
    self.postpone = postpone
    self.dismiss = dismiss
    super.init(frame: .zero)
    let settings = config.tomorrowNote
    material = .popover
    state = .active
    wantsLayer = true
    layer?.cornerRadius = config.appearance.bubbleRadius
    layer?.masksToBounds = true
    let heading = NSTextField(labelWithString: settings.deliveryLabel)
    heading.font = .preferredFont(forTextStyle: .headline)
    let close = NoteCardButton(image: NSImage(systemSymbolName: "xmark.circle", accessibilityDescription: settings.closeLabel)!,
                               target: self, action: #selector(closeCard))
    close.isBordered = false
    close.setAccessibilityLabel(settings.closeLabel)
    let top = NSStackView(views: [heading, NSView(), close])
    let text = NSTextField(wrappingLabelWithString: note.text)
    text.lineBreakMode = .byCharWrapping
    text.maximumNumberOfLines = 0
    let paper = PaperButton(title: settings.envelope + " " + settings.acceptLabel, target: self, action: #selector(acceptNote))
    paper.dragThreshold = config.dragThreshold
    paper.bezelStyle = .rounded
    let controls = NSStackView(views: [paper])
    if !note.deferred {
      let nest = NoteCardButton(title: settings.nest + " " + settings.deferLabel, target: self, action: #selector(deferNote))
      nest.bezelStyle = .rounded
      nest.toolTip = settings.dragHint
      paper.nest = nest
      paper.postpone = postpone
      controls.addArrangedSubview(nest)
    }
    let contents = NSStackView(views: [top, text, controls])
    contents.orientation = .vertical
    contents.alignment = .leading
    contents.spacing = config.appearance.cardSpacing
    contents.translatesAutoresizingMaskIntoConstraints = false
    addSubview(contents)
    let inset = config.margin
    NSLayoutConstraint.activate([
      widthAnchor.constraint(equalToConstant: width),
      contents.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
      contents.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
      contents.topAnchor.constraint(equalTo: topAnchor, constant: inset),
      contents.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -inset),
      top.widthAnchor.constraint(equalTo: contents.widthAnchor),
      text.widthAnchor.constraint(equalTo: contents.widthAnchor)
    ])
  }

  required init?(coder: NSCoder) { nil }
  @objc private func acceptNote() { accept() }
  @objc private func deferNote() { postpone() }
  @objc private func closeCard() { dismiss() }
}

final class TomorrowNotePanel {
  private let panel: NSPanel
  private var visibleNote: TomorrowNote?
  private weak var owner: Buddy?
  private var anchor: NSRect?
  private var display: NSRect?
  private var localMonitor, globalMonitor: Any?

  init() {
    panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    panel.isReleasedWhenClosed = false
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.isExcludedFromWindowsMenu = true
    panel.hidesOnDeactivate = false
    panel.becomesKeyOnlyIfNeeded = true
    panel.level = .floating
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
  }

  func hide() {
    if let localMonitor { NSEvent.removeMonitor(localMonitor) }
    if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
    localMonitor = nil
    globalMonitor = nil
    if panel.isVisible { panel.orderOut(nil) }
    panel.contentView = nil
    visibleNote = nil
    owner = nil
    anchor = nil
    display = nil
  }

  private func dismiss() {
    let id = visibleNote?.id, buddy = owner
    hide()
    if let id { buddy?.closeTomorrowNoteReceipt(id) }
  }

  func update(buddy: Buddy, pet: PetPanel, available: Bool) {
    guard let note = buddy.state.tomorrowNote, note.delivered else {
      if visibleNote != nil { hide() }
      return
    }
    guard available, !buddy.displayPaused, pet.isVisible, let area = pet.screen?.visibleFrame,
          note.receiptClosed != true else {
      if visibleNote != nil { hide() }
      return
    }
    if visibleNote != note {
      hide()
      let width = min(area.width, buddy.c.appearance.taskWidth)
      let card = TomorrowNoteCard(note: note, config: buddy.c, width: width, accept: { [weak self, weak buddy] in
        guard self?.visibleNote == note else { return }
        buddy?.acceptTomorrowNote(note.id)
        self?.hide()
      }, postpone: { [weak self, weak buddy] in
        guard self?.visibleNote == note else { return }
        buddy?.deferTomorrowNote(note.id)
        self?.hide()
      }, dismiss: { [weak self] in self?.dismiss() })
      panel.contentView = card
      panel.setContentSize(card.fittingSize)
      visibleNote = note
      owner = buddy
      panel.setAccessibilityLabel(buddy.c.tomorrowNote.title)
      let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
      localMonitor = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
        if let self, event.window !== self.panel { self.dismiss() }
        return event
      }
      globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in self?.dismiss() }
    }
    if anchor != pet.frame || display != area {
      let size = buddy.c.petSize
      let rect = pet.convertToScreen(CGRect(x: buddy.x - size / 2, y: 0, width: size, height: size))
      panel.setFrame(TasteOfferPanel.placement(size: panel.frame.size, pet: rect, area: area, gap: buddy.c.margin), display: false)
      anchor = pet.frame
      display = area
    }
    if !panel.isVisible { panel.orderFrontRegardless() }
  }
}
