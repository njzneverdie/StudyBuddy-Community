import AppKit
import ApplicationServices

final class ActivityMonitor: NSObject {
  let b: Buddy
  var timer: Timer?
  private enum Hold: Hashable { case system, display, session }
  private var holds: Set<Hold> = []
  var suspended: Bool { !holds.isEmpty }
  var onAvailabilityChange: (() -> Void)?
  init(_ buddy: Buddy, center: NotificationCenter = NSWorkspace.shared.notificationCenter) {
    b = buddy
    super.init()
    center.addObserver(
      self, selector: #selector(sample), name: NSWorkspace.didActivateApplicationNotification,
      object: nil)
    for name in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification,
                 NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification,
                 NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
      center.addObserver(self, selector: #selector(availability(_:)), name: name, object: nil)
    }
    timer = Timer.scheduledTimer(withTimeInterval: b.c.pollSeconds, repeats: true) {
      [weak self] _ in self?.sample()
    }
    sample()
  }
  deinit { timer?.invalidate() }

  @objc private func availability(_ notification: Notification) {
    let wasSuspended = suspended
    switch notification.name {
    case NSWorkspace.willSleepNotification: holds.insert(.system)
    case NSWorkspace.didWakeNotification: holds.remove(.system)
    case NSWorkspace.screensDidSleepNotification: holds.insert(.display)
    case NSWorkspace.screensDidWakeNotification: holds.remove(.display)
    case NSWorkspace.sessionDidResignActiveNotification: holds.insert(.session)
    case NSWorkspace.sessionDidBecomeActiveNotification: holds.remove(.session)
    default: return
    }
    guard suspended != wasSuspended else { return }
    if suspended {
      b.taskCompanion.update(now: b.uptime, activity: nil)
      b.settle(b.activity)
      b.updateFocus(studying: false)
      b.lastWashTick = nil
      b.wateringSince = nil
      b.offline = true
    } else {
      b.offline = true
      b.requestSync?()
      b.changed = Date()
      sample()
    }
    onAvailabilityChange?()
  }
  @objc func sample() {
    guard !suspended else { return }
    let app = NSWorkspace.shared.frontmostApplication
    let allowed = AXIsProcessTrusted()
    if b.trusted != allowed { b.trusted = allowed }
    var title = ""
    if allowed, let pid = app?.processIdentifier {
      let element = AXUIElementCreateApplication(pid)
      var window: CFTypeRef?
      if AXUIElementCopyAttributeValue(element, kAXFocusedWindowAttribute as CFString, &window)
        == .success,
        let window, CFGetTypeID(window) == AXUIElementGetTypeID()
      {
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(
          window as! AXUIElement, kAXTitleAttribute as CFString, &value) == .success
        {
          title = value as? String ?? ""
        }
      }
    }
    let idle = CGEventSource.secondsSinceLastEventType(
      .combinedSessionState, eventType: CGEventType(rawValue: UInt32.max)!)
    let next = ActivityClassifier.classify(
      app: app?.localizedName ?? "", title: title, idle: idle, config: b.c)
    b.receiveActivity(next)
  }
}
