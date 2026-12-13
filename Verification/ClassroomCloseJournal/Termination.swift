import AppKit

// Exercise AppKit's actual terminateLater run loop without activating or opening a window.
@MainActor
private final class QuitProbe: NSObject, NSApplicationDelegate {
  let directory: URL
  let offline: Bool
  let journal: ClassroomCloseJournal
  init(directory: URL, offline: Bool) {
    self.directory = directory
    self.offline = offline
    journal = ClassroomCloseJournal(directory: directory, retryDelay: .milliseconds(40)) { _ in
      if offline {
        try? await Task.sleep(for: .seconds(10))
        return false
      }
      try? await Task.sleep(for: .milliseconds(150))
      return true
    }
  }
  func applicationDidFinishLaunching(_ notification: Notification) {
    do { try journal.track(String(repeating: "f", count: 64)) }
    catch { exit(2) }
    if offline {
      // This reentrant path blocks main-queue tasks inside AppKit's termination modal loop.
      DispatchQueue.main.async { NSApp.terminate(nil) }
    } else {
      _ = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: false) { _ in
        MainActor.assumeIsolated { NSApp.terminate(nil) }
      }
    }
  }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    journal.closeActive()
    let waiting = journal.replyWhenClosed(within: 0.35) { sender.reply(toApplicationShouldTerminate: true) }
    guard waiting else { exit(3) }
    return .terminateLater
  }
  func applicationWillTerminate(_ notification: Notification) {
    let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path)
    let shouldRemain = files?.filter { $0.hasSuffix(".room") }.count
    guard shouldRemain == (offline ? 1 : 0) else { exit(4) }
    print(offline ? "PASS real AppKit quit bounded when offline; journal retained." : "PASS real AppKit quit waited for directory acknowledgement and cleared the journal.")
  }
}

@main @MainActor
enum Termination {
  static func main() {
    let probe = QuitProbe(directory: URL(fileURLWithPath: CommandLine.arguments[1]),
                          offline: CommandLine.arguments[2] == "offline")
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    app.delegate = probe
    withExtendedLifetime(probe) { app.run() }
  }
}
