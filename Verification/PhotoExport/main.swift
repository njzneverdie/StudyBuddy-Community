import Foundation

func check(_ condition: @autoclosure () throws -> Bool, _ label: String) throws {
  guard try condition() else { throw NSError(domain: "StudyBuddy.PhotoExport", code: 1, userInfo: [NSLocalizedDescriptionKey: label]) }
  print("PASS", label)
}
let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: root) }
let box = PhotoOutbox(root: root)
try check(!FileManager.default.fileExists(atPath: box.manifestURL.path), "no export before opt-in")
try box.create()
var journal = PhotoTransferJournal(session: UUID(), started: Date())
let expiration = Date(timeIntervalSince1970: 1_798_000_000.25)
try box.save(journal)
try check(!FileManager.default.fileExists(atPath: box.manifestURL.path), "a saved journal alone cannot grant or extend a transfer lease")
let a = PhotoTransferItem(id: UUID(), filename: "IMG_0001.heic", size: 1, sha256: String(repeating: "0", count: 64))
let b = PhotoTransferItem(id: UUID(), filename: "IMG_0001.heic", size: 2, sha256: String(repeating: "1", count: 64))
let c = PhotoTransferItem(id: UUID(), filename: "IMG_0002.heic", size: 3, sha256: String(repeating: "2", count: 64))
for (asset, item) in [("a", a), ("b", b), ("c", c)] {
  try Data(repeating: 17, count: Int(item.size)).write(to: box.file(item.id))
  journal.pending.append(.init(asset: asset, item: item))
}
try box.save(journal)
try check(try box.load().pending.map(\.item.id) == [a.id, b.id, c.id], "pending transfer IDs survive relaunch")
try box.reconcile(&journal, allowed: ["a", "b", "c"], validUntil: expiration)
let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: box.manifestURL)) as! [String: Any]
let entries = manifest["items"] as! [[String: Any]]
try check(Set(manifest.keys) == ["version", "session", "items", "validUntil"] && entries.count == 3, "published transfer list includes a bounded consent lease")
try check(entries.allSatisfy { Set($0.keys) == ["id","filename","size","sha256"] }, "private Photos identifiers stay off the wire")
try check(entries[0]["id"] as? String != entries[1]["id"] as? String, "different assets with the same filename get different transfer IDs")
try check(manifest["validUntil"] as? Double == expiration.timeIntervalSince1970, "deadline uses Unix seconds, including its fractional part")
let before = try Data(contentsOf: box.manifestURL)
try box.save(journal)
try check(try Data(contentsOf: box.manifestURL) == before, "journal maintenance does not renew a published lease")
let renewal = expiration.addingTimeInterval(30)
try box.reconcile(&journal, allowed: ["a", "b", "c"], validUntil: renewal)
let updated = try JSONSerialization.jsonObject(with: Data(contentsOf: box.manifestURL)) as! [String: Any]
try check(updated["validUntil"] as? Double == renewal.timeIntervalSince1970 && (updated["items"] as? [[String: Any]])?.count == 3,
          "unchanged pending photos receive a fresh deadline after revalidation")
func acknowledge(session: UUID, _ ids: [UUID]) throws {
  try JSONEncoder().encode(PhotoTransferReceipt(version: 1, session: session, ids: ids)).write(to: box.receiptURL, options: .atomic)
}
try acknowledge(session: UUID(), [a.id])
try box.reconcile(&journal, allowed: ["a", "b", "c"], validUntil: renewal)
try check(journal.pending.count == 3, "receipt from an earlier session cannot remove a pending original")
try Data("partial".utf8).write(to: box.receiptURL)
try box.reconcile(&journal, allowed: ["a","b","c"], validUntil: renewal)
try check(journal.pending.count == 3, "partially copied receipt leaves all pending bytes intact")
try acknowledge(session: journal.session, [a.id, UUID()])
try box.reconcile(&journal, allowed: ["a", "b"], validUntil: renewal)
let scoped = try JSONSerialization.jsonObject(with: Data(contentsOf: box.manifestURL)) as! [String: Any]
try check((scoped["items"] as? [[String: Any]])?.compactMap { $0["id"] as? String } == [b.id.uuidString],
          "only still-visible pending photos are published when a limited scope narrows")
try check(journal.delivered == ["a"] && journal.pending.map(\.asset) == ["b"], "exact acknowledgement and narrowed limited access are reconciled")
try check(!FileManager.default.fileExists(atPath: box.file(a.id).path) && !FileManager.default.fileExists(atPath: box.file(c.id).path), "acknowledged and no-longer-authorized copies are cleaned up")
try check(FileManager.default.fileExists(atPath: box.file(b.id).path), "remaining authorized original is retained")
try FileManager.default.removeItem(at: box.manifestURL)
let orphan = box.folder.appendingPathComponent(UUID().uuidString + ".part")
try Data([13]).write(to: orphan)
try box.reconcile(&journal, allowed: ["b"], validUntil: renewal)
try check(FileManager.default.fileExists(atPath: box.manifestURL.path) && !FileManager.default.fileExists(atPath: orphan.path), "interrupted publication is repaired and a partial export discarded")
try box.clear()
try check(!FileManager.default.fileExists(atPath: root.path), "stopping removes the app-owned export and journal")
