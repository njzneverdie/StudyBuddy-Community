import AppKit
import SwiftUI

@MainActor
final class ClassroomPanel {
  private final class Overlay: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
  }

  var onSeatClick: ((ClassroomSeat, NSRect) -> Void)? {
    didSet { reposition() }
  }

  private let panel: NSPanel
  private let metrics: ClassroomMetrics?
  private weak var pet: NSWindow?
  private var offlineLastSeen: Date?
  private var seats: [ClassroomSeat] = []
  private var displayObserver: NSObjectProtocol?
  private var petObservers: [NSObjectProtocol] = []
  private var needsFront = true
  private var headWindows: [UUID: NSPanel] = [:]
  private var expiryTimer: Timer?

  init(metrics: ClassroomMetrics? = .bundled) {
    self.metrics = metrics
    panel = Overlay(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.level = .floating
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    panel.hidesOnDeactivate = false
    panel.ignoresMouseEvents = true
    panel.animationBehavior = .none
    panel.isReleasedWhenClosed = false
    panel.title = "StudyBuddy 自習教室"
    displayObserver = observe(NSApplication.didChangeScreenParametersNotification, object: nil)
  }

  func update(members: [ClassroomSeat], avoiding newPet: NSWindow?, offlineLastSeen: Date? = nil) {
    let movedScreen = pet !== newPet
    if movedScreen {
      for observer in petObservers { NotificationCenter.default.removeObserver(observer) }
      pet = newPet
      petObservers = newPet.map { window in
        [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didChangeScreenNotification]
          .map { observe($0, object: window) }
      } ?? []
    }
    guard seats != members || movedScreen || self.offlineLastSeen != offlineLastSeen else { return }
    self.offlineLastSeen = offlineLastSeen
    seats = members
    guard !members.isEmpty else {
      expiryTimer?.invalidate()
      expiryTimer = nil
      clearHeadWindows(except: [])
      panel.orderOut(nil)
      panel.contentView = nil
      needsFront = true
      return
    }
    reposition()
  }

  private func observe(_ name: NSNotification.Name, object: AnyObject?) -> NSObjectProtocol {
    NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.reposition() }
    }
  }

  private func reposition() {
    guard let metrics, !seats.isEmpty,
          let screen = pet?.screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
    let layout = ClassroomSceneLayout(seats: seats, metrics: metrics, offlineLastSeen: offlineLastSeen)
    let size = layout.size
    let obstacle = pet?.isVisible == true ? pet?.frame : nil
    let frame = ClassroomLayout.frame(size: size, visible: screen.visibleFrame, avoiding: obstacle, margin: metrics.screenMargin)
    guard frame.width > 0, frame.height > 0 else { return }
    let scale = min(frame.width / size.width, frame.height / size.height)
    let scene = ClassroomScene(layout: layout, metrics: metrics)
      .scaleEffect(scale).frame(width: frame.width, height: frame.height)
    if let view = panel.contentView as? NSHostingView<AnyView> {
      view.rootView = AnyView(scene)
    } else {
      let view = NSHostingView(rootView: AnyView(scene))
      view.sizingOptions = []
      panel.contentView = view
    }
    if frame != panel.frame { panel.setFrame(frame, display: true) }
    if needsFront || !panel.isVisible {
      panel.orderFrontRegardless()
      needsFront = false
    }
    updateHitTargets(layout: layout, frame: frame)
    expiryTimer?.invalidate()
    expiryTimer = nil
    if let next = layout.nextExpiry {
      let timer = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in
        MainActor.assumeIsolated { self?.reposition() }
      }
      RunLoop.main.add(timer, forMode: .common)
      expiryTimer = timer
    }
  }

  private func clearHeadWindows(except ids: Set<UUID>) {
    for id in Array(headWindows.keys) where !ids.contains(id) {
      guard let hit = headWindows.removeValue(forKey: id) else { continue }
      panel.removeChildWindow(hit)
      hit.orderOut(nil)
    }
  }

  private func updateHitTargets(layout: ClassroomSceneLayout, frame: CGRect) {
    guard onSeatClick != nil else { clearHeadWindows(except: []); return }
    clearHeadWindows(except: Set(layout.placements.filter { $0.head != nil }.map(\.id)))
    for placement in layout.placements {
      guard let head = placement.head else { continue }
      let rect = layout.screenRect(for: head, panel: frame).integral
      let hit: NSPanel
      if let existing = headWindows[placement.id] {
        hit = existing
      } else {
        let id = placement.id
        hit = Overlay(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        hit.isOpaque = false
        hit.hasShadow = false
        hit.hidesOnDeactivate = false
        hit.animationBehavior = .none
        hit.level = panel.level
        hit.collectionBehavior = panel.collectionBehavior
        // WindowServer may send clicks through a fully zero-alpha pixel.
        hit.backgroundColor = .black.withAlphaComponent(1 / CGFloat(UInt8.max))
        let button = ClassroomHeadButton(frame: CGRect(origin: .zero, size: rect.size))
        button.onClick = { [weak self, weak hit] in
          guard let self, self.offlineLastSeen == nil, let hit, let current = self.seats.first(where: { $0.id == id && !$0.isAway }) else { return }
          self.onSeatClick?(current, hit.frame)
        }
        hit.contentView = button
        headWindows[id] = hit
        panel.addChildWindow(hit, ordered: .above)
      }
      hit.contentView?.setAccessibilityLabel("點選" + placement.member.name + "的吉娃娃留言")
      hit.contentView?.setAccessibilityIdentifier("classroom.head." + placement.id.uuidString)
      if hit.frame != rect { hit.setFrame(rect, display: false) }
    }
  }

  deinit {
    expiryTimer?.invalidate()
    if let displayObserver { NotificationCenter.default.removeObserver(displayObserver) }
    for observer in petObservers { NotificationCenter.default.removeObserver(observer) }
  }
}


@MainActor
final class ClassroomHeadButton: NSButton {
  var onClick: (() -> Void)?

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    title = ""
    isBordered = false
    isTransparent = true
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    focusRingType = .none
    target = self
    action = #selector(clicked)
  }

  required init?(coder: NSCoder) { nil }
  override var acceptsFirstResponder: Bool { false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func accessibilityPerformPress() -> Bool {
    guard isEnabled, let onClick else { return false }
    onClick()
    return true
  }
  @objc private func clicked() { onClick?() }
}
