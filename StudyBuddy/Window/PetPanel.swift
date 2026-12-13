import AppKit
import Combine
import SwiftUI

private final class PetHostingView: NSHostingView<PetView> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class PetClickView: NSView {
  var pressPet: (() -> Void)?
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func accessibilityPerformPress() -> Bool {
    guard let pressPet else { return false }
    pressPet()
    return true
  }
}

private final class PetClickPanel: NSPanel {
  override func sendEvent(_ event: NSEvent) {
    switch event.type {
    case .leftMouseDown, .leftMouseDragged, .leftMouseUp:
      (parent as? PetPanel)?.sendEvent(event)
    default: super.sendEvent(event)
    }
  }
}

final class PetPanel: NSPanel {
  let b: Buddy
  private let clickPanel: PetClickPanel
  private var positionObserver: AnyCancellable?
  var tick: Timer?
  var onClick: (() -> Void)?
  var canPlay: () -> Bool = { true }
  var onVisit: (() -> Void)?
  var onHover: ((Bool) -> Void)?
  var press: NSPoint?
  var start: NSPoint = .zero
  var dragged = false
  var hovered = false
  init(_ buddy: Buddy) {
    b = buddy
    let c = buddy.c
    clickPanel = PetClickPanel(
      contentRect: NSRect(x: 0, y: 0, width: c.petSize, height: c.petSize),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    super.init(
      contentRect: NSRect(x: 0, y: 0, width: c.width, height: c.height),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    isOpaque = false
    backgroundColor = .clear
    hasShadow = false
    level = .floating
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    hidesOnDeactivate = false
    ignoresMouseEvents = true
    contentView = PetHostingView(rootView: PetView(b: b))
    // The rendered scene stays in this window. WindowServer can route a click on
    // the pet even when no pointer-movement event or animation tick preceded it.
    clickPanel.isOpaque = false
    // Fully transparent pixels may be excluded from WindowServer hit testing.
    // One 8-bit alpha step retains the whole rectangular input surface.
    clickPanel.backgroundColor = NSColor.black.withAlphaComponent(1 / CGFloat(UInt8.max))
    clickPanel.hasShadow = false
    clickPanel.hidesOnDeactivate = false
    clickPanel.level = level
    clickPanel.collectionBehavior = collectionBehavior
    let hitView = PetClickView()
    hitView.setAccessibilityElement(true)
    hitView.setAccessibilityRole(.button)
    hitView.setAccessibilityLabel("吉娃娃的頭，查看 AI 用量與待辦")
    hitView.setAccessibilityIdentifier("pet.head")
    hitView.pressPet = { [weak self] in self?.activatePet(patHead: true) }
    clickPanel.contentView = hitView
    positionObserver = b.$x.removeDuplicates().sink { [weak self] x in
      self?.positionClickPanel(at: x)
    }
    if !setFrameUsingName("StudyBuddyPet")
      || !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) })
    {
      if let area = NSScreen.main?.visibleFrame {
        setFrameOrigin(.init(x: area.maxX - c.width - c.margin, y: area.minY + c.margin))
      }
    }
  }

  override func orderFrontRegardless() {
    super.orderFrontRegardless()
    startMotionIfVisible()
  }

  func setDisplayPaused(_ paused: Bool) {
    guard b.displayPaused != paused else { return }
    b.displayPaused = paused
    if paused {
      if hovered { onHover?(false) }
      stopMotion()
    } else { startMotionIfVisible() }
  }

  private func startMotionIfVisible() {
    guard tick == nil, isVisible, !b.displayPaused else { return }
    positionClickPanel(at: b.x)
    addChildWindow(clickPanel, ordered: .above)
    let c = b.c
    var last = ProcessInfo.processInfo.systemUptime
    let timer = Timer(timeInterval: 1 / c.fps, repeats: true) { [weak self] _ in
      guard let self else { return }
      let buddy = self.b
      let now = ProcessInfo.processInfo.systemUptime
      let dt = min(now - last, 2 / c.fps)
      last = now
      guard self.isVisible else { return }
      buddy.notices()
      buddy.garden(now: Date())
      let pt = self.convertPoint(fromScreen: NSEvent.mouseLocation)
      let hit = self.containsPet(at: pt)
      if self.press == nil {
        let table = buddy.tableRect
        let dish = table.contains(pt) ? buddy.visibleMeal(Date()).flatMap {
          buddy.c.dailyLife.dish(at: pt, in: table, meal: $0)
        } : nil
        let crop = buddy.canHarvest && buddy.cropRect.contains(pt)
        let blanket = buddy.bedtimeBlanketHitRect(at: Date())?.contains(pt) == true
        self.ignoresMouseEvents = !blanket && dish == nil && !crop && buddy.visitorRect?.contains(pt) != true
        if self.hovered != hit {
          self.hovered = hit
          self.onHover?(hit)
        }
        let playing = buddy.playWithCursor(pt, now: now, dt: dt, available: !hit && self.canPlay())
        if !playing && (!hit || buddy.approachingMeal) { buddy.advance(dt) }
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    tick = timer
  }

  private func stopMotion() {
    b.cursorPlay.stop(at: b.uptime, settings: b.c.cursorPlay)
    b.cancelHobby()
    if clickPanel.parent === self { removeChildWindow(clickPanel) }
    clickPanel.orderOut(nil)
    tick?.invalidate()
    tick = nil
    press = nil
    hovered = false
    ignoresMouseEvents = true
  }

  override func orderOut(_ sender: Any?) {
    stopMotion()
    super.orderOut(sender)
  }

  deinit { tick?.invalidate() }
  private func positionClickPanel(at x: CGFloat) {
    let origin = convertPoint(toScreen: NSPoint(x: x - b.c.petSize / 2, y: 0))
    if origin != clickPanel.frame.origin { clickPanel.setFrameOrigin(origin) }
  }

  func isPetClick(_ event: NSEvent) -> Bool {
    if event.window === clickPanel { return true }
    return event.window === self && containsPet(at: event.locationInWindow)
  }

  func containsPet(at point: NSPoint) -> Bool {
    abs(point.x - b.x) <= b.c.petSize / 2 && (0...b.c.petSize).contains(point.y)
  }

  override func sendEvent(_ event: NSEvent) {
    guard event.type == .leftMouseDown || event.type == .leftMouseDragged || event.type == .leftMouseUp else {
      super.sendEvent(event)
      return
    }
    let screenPoint = (event.window ?? self).convertPoint(toScreen: event.locationInWindow)
    switch event.type {
    case .leftMouseDown:
      b.cursorPlay.stop(at: b.uptime, settings: b.c.cursorPlay)
      press = screenPoint
      start = frame.origin
      dragged = false
    case .leftMouseDragged:
      guard let press else { return }
      let dx = screenPoint.x - press.x
      let dy = screenPoint.y - press.y
      if hypot(dx, dy) > b.c.dragThreshold { dragged = true }
      if dragged {
        setFrameOrigin(.init(x: start.x + dx, y: start.y + dy))
        onHover?(false)
      }
    case .leftMouseUp:
      guard press != nil else { return }
      press = nil
      let pt = convertPoint(fromScreen: screenPoint)
      let size = b.c.petSize
      if dragged {
        saveFrame(usingName: "StudyBuddyPet")
      } else if containsPet(at: pt) {
        activatePet(patHead: abs(pt.x - b.x) <= size * b.c.companion.headHalfWidth
                    && pt.y >= size * b.c.companion.headMin && pt.y < size)
      } else if b.bedtimeBlanketHitRect(at: Date())?.contains(pt) == true {
        _ = b.tuckBlanket(at: Date())
      } else if b.visitorRect?.contains(pt) == true {
        onVisit?()
      } else if let meal = b.visibleMeal(Date()),
        let choice = b.c.dailyLife.dish(at: pt, in: b.tableRect, meal: meal)
      {
        onHover?(false)
        b.serve(choice)
      } else if b.cropRect.contains(pt),
                b.harvest(at: Date(), byHand: true) {
        onHover?(false)
      }
    default: break
    }
  }

  private func activatePet(patHead: Bool) {
    if patHead { b.patHead() }
    onClick?()
  }
}

enum PetPopoverPlacement {
  static func anchor(above pet: NSPoint, content: NSSize, in area: NSRect, margin: CGFloat)
    -> (point: NSPoint, edge: NSRectEdge) {
    let halfWidth = min(content.width / 2 + margin, area.width / 2)
    let x = min(max(pet.x, area.minX + halfWidth), area.maxX - halfWidth)
    let roomAbove = area.maxY - pet.y
    let above = roomAbove >= content.height + margin || roomAbove >= pet.y - area.minY
    return (NSPoint(x: x, y: pet.y), above ? .maxY : .minY)
  }

}

final class PetPopover: NSPopover {
  private var windowObservers: [NSObjectProtocol] = []
  private var editingObservers: [NSObjectProtocol] = []
  private var mouseMonitors: [Any] = []
  private var trackingMenus = Set<ObjectIdentifier>()

  deinit {
    for observer in windowObservers { NotificationCenter.default.removeObserver(observer) }
    stopEditingMonitors()
  }

  func revealForEditing(above point: NSPoint, in view: NSView, margin: CGFloat,
                        keepingOpenFor isAnchorClick: ((NSEvent) -> Bool)? = nil) {
    if !isShown {
      show(above: point, in: view, margin: margin)
    }
    guard let window = contentViewController?.view.window, isShown else { return }
    window.makeKeyAndOrderFront(nil)
    guard editingObservers.isEmpty else { return }
    let center = NotificationCenter.default
    editingObservers.append(center.addObserver(forName: NSPopover.didCloseNotification, object: self, queue: .main) { [weak self] _ in
      self?.stopEditingMonitors()
    })
    for name in [NSMenu.didBeginTrackingNotification, NSMenu.didEndTrackingNotification] {
      editingObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
        guard let menu = note.object as? NSMenu else { return }
        let id = ObjectIdentifier(menu)
        if note.name == NSMenu.didBeginTrackingNotification { self?.trackingMenus.insert(id) }
        else { self?.trackingMenus.remove(id) }
      })
    }
    let dismiss = { [weak self, weak window] in
      guard let self, let window, self.isShown, self.trackingMenus.isEmpty,
            NSApp.modalWindow == nil, window.attachedSheet == nil else { return }
      self.close()
    }
    editingObservers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: NSApp, queue: .main) { _ in
      dismiss()
    })
    let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
    if let monitor = NSEvent.addLocalMonitorForEvents(matching: clicks, handler: { [weak window] event in
      guard let window, let target = event.window, isAnchorClick?(event) != true,
            target.level < .popUpMenu, !target.isSheet, !(target is NSSavePanel) else { return event }
      var owner: NSWindow? = target
      while let candidate = owner {
        if candidate === window { return event }
        owner = candidate.sheetParent ?? candidate.parent
      }
      dismiss()
      return event
    }) { mouseMonitors.append(monitor) }
    if let monitor = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak window] _ in
      // Clicking a candidate in an input method's window is part of editing this field.
      if NSApp.isActive, let editor = window?.firstResponder as? NSTextInputClient, editor.hasMarkedText() { return }
      dismiss()
    }) {
      mouseMonitors.append(monitor)
    }
  }

  private func stopEditingMonitors() {
    for monitor in mouseMonitors { NSEvent.removeMonitor(monitor) }
    for observer in editingObservers { NotificationCenter.default.removeObserver(observer) }
    mouseMonitors.removeAll()
    editingObservers.removeAll()
    trackingMenus.removeAll()
  }

  func show(above point: NSPoint, in view: NSView, margin: CGFloat) {
    guard let host = view.window, let content = contentViewController?.view else { return }
    let pet = host.convertPoint(toScreen: point)
    guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pet) }) ?? host.screen else { return }
    let placement = PetPopoverPlacement.anchor(above: pet, content: content.fittingSize, in: screen.visibleFrame, margin: margin)
    let local = view.convert(host.convertPoint(fromScreen: placement.point), from: nil)
    for observer in windowObservers { NotificationCenter.default.removeObserver(observer) }
    windowObservers.removeAll()
    show(relativeTo: NSRect(origin: local, size: NSSize(width: 1, height: 1)),
         of: view, preferredEdge: placement.edge)
    guard let window = content.window else { return }
    // AppKit repositions the popover after animation and when SwiftUI content changes height.
    let fit = { [weak window, weak self] in
      guard self?.isShown == true, let window else { return }
      let area = screen.visibleFrame
      let frame = window.frame
      let x = max(area.minX, min(frame.minX, area.maxX - frame.width))
      let y = max(area.minY, min(frame.minY, area.maxY - frame.height))
      let origin = NSPoint(x: x, y: y)
      if origin != frame.origin { window.setFrameOrigin(origin) }
    }
    for change in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
      windowObservers.append(NotificationCenter.default.addObserver(forName: change, object: window, queue: .main) { _ in
        DispatchQueue.main.async { fit() }
      })
    }
    fit()
    DispatchQueue.main.async { fit() }
  }
}
