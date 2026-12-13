import Foundation

struct PhotoTransferRules: Decodable {
  let directory: String
  let maximumPendingPhotos: Int
  let maximumPendingBytes: Int64
  let refreshSeconds: Int
  let consentLeaseSeconds: TimeInterval

  static let shared: Self = {
    struct Configuration: Decodable { let photoTransfer: PhotoTransferRules }
    guard let url = Bundle.main.url(forResource: "config", withExtension: "json"),
          let data = try? Data(contentsOf: url),
          let rules = try? JSONDecoder().decode(Configuration.self, from: data).photoTransfer,
          !["", ".", ".."].contains(rules.directory), rules.directory == (rules.directory as NSString).lastPathComponent,
          rules.maximumPendingPhotos > 0, rules.maximumPendingBytes > 0, rules.refreshSeconds > 0,
          rules.consentLeaseSeconds.isFinite, rules.consentLeaseSeconds > 0
    else { preconditionFailure("Invalid photo transfer configuration") }
    return rules
  }()
}

struct PhotoTransferItem: Codable {
  let id: UUID
  let filename: String
  let size: Int64
  let sha256: String
}

struct PhotoTransferManifest: Encodable {
  let version = 1
  let session: UUID
  let items: [PhotoTransferItem]
  let validUntil: TimeInterval
}

struct PhotoTransferReceipt: Codable {
  let version: Int
  let session: UUID
  let ids: [UUID]
}

struct PhotoTransferJournal: Codable {
  struct Pending: Codable {
    let asset: String
    let item: PhotoTransferItem
  }
  let session: UUID
  let started: Date
  var delivered = Set<String>()
  var pending: [Pending] = []
}

struct PhotoOutbox {
  let root: URL
  var folder: URL { root.appendingPathComponent("outbox", isDirectory: true) }
  var journalURL: URL { root.appendingPathComponent("journal.json") }
  var receiptURL: URL { root.appendingPathComponent("receipt.json") }
  var manifestURL: URL { folder.appendingPathComponent("manifest.json") }
  func file(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString + ".photo") }

  func create() throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var excluded = root
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try excluded.setResourceValues(values)
  }

  func load() throws -> PhotoTransferJournal {
    try JSONDecoder().decode(PhotoTransferJournal.self, from: Data(contentsOf: journalURL))
  }

  func save(_ journal: PhotoTransferJournal) throws {
    // Commit the journal first so an interrupted publication can reuse each transfer ID.
    try JSONEncoder().encode(journal).write(to: journalURL, options: .atomic)
  }

  private func publish(_ journal: PhotoTransferJournal, validUntil: Date) throws {
    let manifest = PhotoTransferManifest(session: journal.session, items: journal.pending.map(\.item),
                                         validUntil: validUntil.timeIntervalSince1970)
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let data = try encoder.encode(manifest)
    if (try? Data(contentsOf: manifestURL)) != data { try data.write(to: manifestURL, options: .atomic) }
  }

  func reconcile(_ journal: inout PhotoTransferJournal, allowed: Set<String>, validUntil: Date) throws {
    // A receipt can be in transit while the paired computer writes it.
    let receipt = try? JSONDecoder().decode(PhotoTransferReceipt.self, from: Data(contentsOf: receiptURL))
    let ids = receipt?.version == 1 && receipt?.session == journal.session ? Set(receipt?.ids ?? []) : []
    let old = journal.pending
    journal.pending.removeAll()
    for entry in old {
      if ids.contains(entry.item.id) {
        journal.delivered.insert(entry.asset)
      } else if allowed.contains(entry.asset), FileManager.default.fileExists(atPath: file(entry.item.id).path) {
        journal.pending.append(entry)
      }
    }
    if old.count != journal.pending.count { try save(journal) }
    try publish(journal, validUntil: validUntil)

    // Only clean files created by this outbox. A lost journal must never re-use old exports.
    let keep = Set(journal.pending.map { $0.item.id.uuidString })
    for url in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
      let stem = url.deletingPathExtension().lastPathComponent
      if UUID(uuidString: stem) != nil && (url.pathExtension == "part" || (url.pathExtension == "photo" && !keep.contains(stem))) {
        try FileManager.default.removeItem(at: url)
      }
    }
  }

  func clear() throws {
    // Unpublish before removing the bytes. A receiver checks the current session before committing.
    if FileManager.default.fileExists(atPath: manifestURL.path) { try FileManager.default.removeItem(at: manifestURL) }
    if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
  }
}
