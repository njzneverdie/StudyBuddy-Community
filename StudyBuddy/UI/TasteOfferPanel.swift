import AppKit

private final class TasteButton: NSButton {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class TasteCard: NSVisualEffectView {
  private let respond: (Bool) -> Void

  init(offer: TasteInvitation, width: CGFloat, respond: @escaping (Bool) -> Void) {
    self.respond = respond
    super.init(frame: .zero)
    material = .popover
    state = .active
    wantsLayer = true
    layer?.cornerRadius = 12
    layer?.masksToBounds = true

    let question = NSTextField(wrappingLabelWithString: "\(offer.symbol)  \(offer.title)好了，要嚐一口嗎？")
    question.font = .preferredFont(forTextStyle: .headline)
    let yes = TasteButton(title: "好，嚐一口", target: self, action: #selector(acceptOffer))
    let no = TasteButton(title: "先不用", target: self, action: #selector(declineOffer))
    for button in [yes, no] {
      button.bezelStyle = .rounded
      button.controlSize = .small
    }
    yes.contentTintColor = .controlAccentColor
    let buttons = NSStackView(views: [yes, no])
    let stack = NSStackView(views: [question, buttons])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 8
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      widthAnchor.constraint(equalToConstant: width),
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
      stack.topAnchor.constraint(equalTo: topAnchor, constant: 10),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
      question.widthAnchor.constraint(equalTo: stack.widthAnchor)
    ])
  }

  required init?(coder: NSCoder) { nil }
  @objc private func acceptOffer() { respond(true) }
  @objc private func declineOffer() { respond(false) }
}

final class TasteOfferPanel {
  private let panel: NSPanel
  private var shownID: UUID?
  private var anchoredWindowFrame: NSRect?
  private var screenArea: NSRect?

  init() {
    panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                    backing: .buffered, defer: true)
    panel.isReleasedWhenClosed = false
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.hidesOnDeactivate = false
    panel.becomesKeyOnlyIfNeeded = true
    panel.level = .floating
    panel.isExcludedFromWindowsMenu = true
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.setAccessibilityLabel("吉娃娃請你嚐一口")
  }

  func hide() {
    if panel.isVisible { panel.orderOut(nil) }
    shownID = nil
    anchoredWindowFrame = nil
    screenArea = nil
  }

  static func placement(size: CGSize, pet: CGRect, area: CGRect, gap: CGFloat) -> CGRect {
    let width = min(size.width, area.width)
    let height = min(size.height, area.height)
    var x = pet.minX - gap - width
    var y = pet.minY
    if x < area.minX {
      x = pet.maxX + gap
      if x + width > area.maxX {
        x = pet.midX - width / 2
        y = pet.maxY + gap + height <= area.maxY ? pet.maxY + gap : pet.minY - gap - height
      }
    }
    return CGRect(x: min(max(area.minX, x), area.maxX - width),
                  y: min(max(area.minY, y), area.maxY - height), width: width, height: height)
  }

  static func content(for offer: TasteInvitation, width: CGFloat,
                      respond: @escaping (Bool) -> Void) -> NSView {
    TasteCard(offer: offer, width: width, respond: respond)
  }

  func update(buddy: Buddy, pet: PetPanel, available: Bool, now: Date) {
    guard available, pet.isVisible, !buddy.displayPaused,
          let offer = buddy.tasteInvitation, now < offer.expiresAt,
          let area = pet.screen?.visibleFrame else { hide(); return }

    if shownID != offer.id {
      let hosting = Self.content(for: offer, width: min(buddy.c.appearance.cardWidth, area.width)) {
        [weak self, weak buddy] accepted in
        guard let self, self.shownID == offer.id else { return }
        _ = buddy?.respondToTaste(offer.id, accept: accepted)
        self.hide()
      }
      panel.contentView = hosting
      panel.setContentSize(hosting.fittingSize)
      shownID = offer.id
      anchoredWindowFrame = nil
    }
    // Keep the buttons still while the dog walks. Only re-anchor after the user moves the pet window.
    if anchoredWindowFrame != pet.frame || screenArea != area {
      let size = buddy.c.petSize
      let petRect = pet.convertToScreen(NSRect(x: buddy.x - size / 2, y: 0, width: size, height: size))
      panel.setFrame(Self.placement(size: panel.frame.size, pet: petRect, area: area, gap: buddy.c.margin),
                     display: false)
      anchoredWindowFrame = pet.frame
      screenArea = area
    }
    if !panel.isVisible { panel.orderFrontRegardless() }
  }
}
