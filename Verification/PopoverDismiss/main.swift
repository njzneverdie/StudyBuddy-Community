import AppKit
import SwiftUI

private final class ClickView: NSView {
  var downCount = 0
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func mouseDown(with event: NSEvent) { downCount += 1 }
}

private func fixture(at point: NSPoint) -> (NSPanel, ClickView) {
  let frame = NSRect(origin: point, size: NSSize(width: 90, height: 36))
  let window = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                       backing: .buffered, defer: false)
  let view = ClickView(frame: NSRect(origin: .zero, size: frame.size))
  window.isReleasedWhenClosed = false
  window.contentView = view
  window.alphaValue = 0
  window.orderBack(nil)
  return (window, view)
}

// NSApp.sendEvent only dispatches in this process. The real mouse never moves.
private func click(_ view: NSView) {
  guard let window = view.window else { fatalError("Detached fixture view") }
  let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
  for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
    let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                  timestamp: ProcessInfo.processInfo.systemUptime,
                                  windowNumber: window.windowNumber, context: nil,
                                  eventNumber: 1, clickCount: 1, pressure: 1)!
    NSApp.sendEvent(event)
  }
}

private func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.07)) }

private var count = 0
private func expect(_ result: Bool, _ description: String) {
  guard result else {
    FileHandle.standardError.write(Data("FAIL \(description)\n".utf8))
    exit(1)
  }
  count += 1
  print("PASS " + description)
}

private func pressCloseInParent() -> Bool {
  // Only the parent fixture is inspected. No accessibility permissions are requested.
  let root = AXUIElementCreateApplication(getppid())
  func value(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var result: CFTypeRef?
    AXUIElementCopyAttributeValue(element, key as CFString, &result)
    return result
  }
  func press(_ element: AXUIElement, depth: Int) -> Bool {
    guard depth < 12 else { return false }
    if value(element, "AXRole") as? String == "AXButton",
       value(element, "AXDescription") as? String == "關閉待辦面板" {
      return AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
    }
    let children = value(element, "AXChildren") as? [AXUIElement] ?? []
    return children.contains { press($0, depth: depth + 1) }
  }
  return press(root, depth: 0)
}

private func exercise() throws {
  let app = NSApplication.shared
  app.setActivationPolicy(.accessory)
  app.finishLaunching()
  guard let screen = NSScreen.main else { fatalError("Run in a logged-in macOS session") }
  let area = screen.visibleFrame
  let (host, anchor) = fixture(at: NSPoint(x: area.midX - 120, y: area.midY))
  let (other, outside) = fixture(at: NSPoint(x: area.maxX - 135, y: area.midY))
  defer { other.orderOut(nil); host.orderOut(nil) }

  let popover = PetPopover()
  popover.animates = false
  popover.behavior = .transient
  let content = ClickView(frame: NSRect(x: 0, y: 0, width: 150, height: 75))
  let controller = NSViewController()
  controller.view = content
  controller.preferredContentSize = content.frame.size
  popover.contentViewController = controller
  defer { popover.close() }
  func open() {
    popover.revealForEditing(above: NSPoint(x: anchor.bounds.midX, y: anchor.bounds.midY),
                             in: anchor, margin: 8, keepingOpenFor: { $0.window === host })
    content.window?.alphaValue = 0
    settle()
    expect(popover.isShown, "pet click opens an editable popover")
  }

  open()
  click(content)
  settle()
  expect(popover.isShown && content.downCount == 1, "click inside reaches its content and keeps the tasks open")
  click(anchor)
  settle()
  expect(popover.isShown && anchor.downCount == 1, "another click on the pet keeps the existing popover open")

  let (child, childView) = fixture(at: NSPoint(x: area.minX + 225, y: area.midY))
  guard let editor = content.window else { fatalError("Missing popover window") }
  editor.addChildWindow(child, ordered: .above)
  click(childView)
  settle()
  expect(popover.isShown && childView.downCount == 1, "click inside an attached editor remains available")
  editor.removeChildWindow(child)
  child.orderOut(nil)

  let picker = NSMenu()
  NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: picker)
  NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: app)
  settle()
  expect(popover.isShown, "a tracking popup menu keeps its task editor")
  NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: picker)

  let confirm = NSPanel(contentRect: child.frame, styleMask: .titled, backing: .buffered, defer: false)
  confirm.alphaValue = 0
  editor.beginSheet(confirm)
  NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: app)
  settle()
  expect(popover.isShown && editor.attachedSheet === confirm, "a confirmation sheet keeps its task editor")
  editor.endSheet(confirm)
  settle()

  click(outside)
  settle()
  expect(!popover.isShown && outside.downCount == 1, "click outside closes the tasks and reaches the original target")
  open()
  click(outside)
  settle()
  expect(!popover.isShown && outside.downCount == 2, "outside dismissal still works after reopening")
  open()
  NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: app)
  settle()
  expect(!popover.isShown, "application deactivation closes the editor")

  open()
  guard let keyWindow = content.window,
        let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: keyWindow.windowNumber,
                                      context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                      isARepeat: false, keyCode: 53) else { fatalError("Missing Escape event") }
  app.sendEvent(escape)
  settle()
  expect(!popover.isShown, "Escape dismisses the editable popover")

  if AXIsProcessTrusted() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let config = try JSONDecoder().decode(Config.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
    let service = RemindersService(try Buddy(config, directory: directory))
    let tasks = PetPopover()
    tasks.animates = false
    tasks.behavior = .transient
    let view = NSHostingController(rootView: TaskPanelView(service: service, close: { [weak tasks] in tasks?.close() }))
    tasks.contentViewController = view
    tasks.revealForEditing(above: .init(x: anchor.bounds.midX, y: anchor.bounds.midY), in: anchor, margin: 8)
    expect(tasks.isShown, "real task view opens for accessibility testing")
    view.view.window?.alphaValue = 0.01
    settle()
    let probe = Process()
    probe.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    probe.arguments = ["--press-close"]
    try probe.run()
    let deadline = Date().addingTimeInterval(5)
    while probe.isRunning && Date() < deadline { settle() }
    if probe.isRunning { probe.terminate() }
    probe.waitUntilExit()
    settle()
    expect(probe.terminationStatus == 0 && !tasks.isShown, "accessible close button dismisses the real task view")
  } else {
    print("SKIP close-button AXPress: test process lacks accessibility permission")
  }
}

if CommandLine.arguments.dropFirst().first == "--press-close" { exit(pressCloseInParent() ? 0 : 1) }
try exercise()
print("\(count) popover checks passed")
