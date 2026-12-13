import AppIntents
import Foundation

@main
struct ExitChecks {
  static func check(_ valid: Bool, _ name: String) {
    precondition(valid, name)
    print("PASS", name)
  }

  static func main() async throws {
    let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let url = destination.appendingPathComponent(PhoneRules.shared.reactionFilename)
    let store = ExitReactionStore.shared
    let usb = ExitReactionStore.usbExportFile
    defer { try? FileManager.default.removeItem(at: usb.deletingLastPathComponent()) }
    let provider = PocketProvider()
    await store.disconnect()
    try PhoneStore.put(nil, for: "exitReaction")
    check(!LeaveDistractingApp.openAppWhenRun, "shortcut runs in the background")
    check(provider.entries(at: Date()).map(\.face) == [.calm], "unconfigured widget has its ordinary portrait")
    try await store.connect(destination)
    let initial = try PhoneReaction.read(url)
    check(initial.face(at: initial.occurred) == .calm, "connecting alone does not create an angry reaction")
    check(!FileManager.default.fileExists(atPath: usb.path), "USB starts with no invented event")
    _ = try await LeaveDistractingApp().perform()
    let published = try PhoneReaction.read(url)
    check(PhoneStore.reaction == published && initial.id != published.id, "actual intent updates widget storage and the shared file")
    check(try PhoneReaction.read(usb) == published, "USB and widget share the exact event")
    let entries = provider.entries(at: published.occurred)
    check(entries.map(\.face) == [.angry, .tired, .calm], "widget changes from angry to tired and then restores the ordinary portrait")
    check(entries.map(\.date) == [published.occurred, published.softens, published.ends], "timeline includes both exact transitions")
    check(provider.entries(at: published.ends).map(\.face) == [.calm], "later widget refresh clears an expired reaction")
    try await store.retry()
    let retried = try PhoneReaction.read(url)
    check(retried == published, "a foreground retry preserves the event identity")
    let saved = try Data(contentsOf: url)
    let unrelated = Data("unrelated content".utf8)
    try unrelated.write(to: url, options: .atomic)
    _ = try await LeaveDistractingApp().perform()
    let offline = PhoneStore.reaction!
    let preserved = try Data(contentsOf: url)
    check(offline.id != published.id && preserved == unrelated, "local shortcut succeeds during a sharing error and preserves an unrelated file")
    check(try PhoneReaction.read(usb) == offline, "USB receives the event when the shared file is unavailable")
    try FileManager.default.removeItem(at: usb)
    try saved.write(to: url, options: .atomic)
    try await store.retry()
    let recovered = try PhoneReaction.read(url)
    check(recovered == offline, "foreground retry delivers the latest local event after file recovery")
    check(try PhoneReaction.read(usb) == offline, "a device upgrade can backfill the latest event")
    await store.disconnect()
    _ = try await LeaveDistractingApp().perform()
    let disconnected = try PhoneReaction.read(url)
    check(disconnected == recovered && PhoneStore.reaction?.id != recovered.id, "disconnect leaves Mac file alone while local reactions continue")
    check(!FileManager.default.fileExists(atPath: usb.path), "stopping sharing removes the USB export and keeps it off")
  }
}
