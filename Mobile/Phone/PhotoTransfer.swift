import CryptoKit
import Foundation
import Photos
import SwiftUI

private enum ExportError: LocalizedError {
  case budget, empty, unreadable, orphanedSession
  var errorDescription: String? {
    switch self {
    case .budget: return "有照片超出目前的暫存容量。"
    case .empty, .unreadable: return "部分照片的原檔目前無法讀取。"
    case .orphanedSession: return "分享紀錄無法讀取，請關閉後重新啟用。"
    }
  }
}

// PhotoKit delivers data chunks on a serial queue. The lock also covers cancellation from another task.
private final class OriginalPhotoWriter: @unchecked Sendable {
  private let lock = NSLock()
  private let manager = PHAssetResourceManager.default()
  private var requestID: PHAssetResourceDataRequestID?
  private var failure: Error?
  private var length: Int64 = 0
  private var digest = SHA256()
  private let handle: FileHandle
  private let budget: Int64

  init(file: URL, budget: Int64) throws {
    self.budget = budget
    try Data().write(to: file, options: [.withoutOverwriting, .completeFileProtectionUntilFirstUserAuthentication])
    handle = try FileHandle(forWritingTo: file)
  }

  func cancel() {
    lock.lock()
    if failure == nil { failure = CancellationError() }
    let id = requestID
    lock.unlock()
    if let id { manager.cancelDataRequest(id) }
  }

  private func receive(_ chunk: Data) {
    lock.lock()
    guard failure == nil else { lock.unlock(); return }
    do {
      guard Int64(chunk.count) <= budget - length else { throw ExportError.budget }
      try handle.write(contentsOf: chunk)
      length += Int64(chunk.count)
      digest.update(data: chunk)
      lock.unlock()
    } catch {
      failure = error
      let id = requestID
      lock.unlock()
      if let id { manager.cancelDataRequest(id) }
    }
  }

  func copy(_ resource: PHAssetResource) async throws -> (Int64, String) {
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        let id = manager.requestData(for: resource, options: options, dataReceivedHandler: receive) { error in
          self.lock.lock()
          let outcome = Result<(Int64, String), Error> {
            try self.handle.close()
            if let failure = self.failure ?? error { throw failure }
            guard self.length > 0 else { throw ExportError.empty }
            return (self.length, self.digest.finalize().map { String(format: "%02x", $0) }.joined())
          }
          self.requestID = nil
          self.lock.unlock()
          continuation.resume(with: outcome)
        }
        lock.lock()
        requestID = id
        let shouldCancel = failure != nil
        lock.unlock()
        if shouldCancel { manager.cancelDataRequest(id) }
      }
    } onCancel: { self.cancel() }
  }
}

private struct PhotoTransferStatus {
  var enabled = PhotoTransferBackground.isEnabled
  var limited = false
  var pending = 0
  var delivered = 0
  var note: String?
}

@available(iOS 26, *)
private final class LibraryObserver: NSObject, PHPhotoLibraryChangeObserver, @unchecked Sendable {
  func photoLibraryDidChange(_ changeInstance: PHChange) {
    Task { _ = await PhotoTransferService.shared.refresh(scan: true) }
  }
}

enum PhotoTransferBackground {
  fileprivate static let key = "StudyBuddy.photoTransfer.session"
  static var isEnabled: Bool { UserDefaults.standard.string(forKey: key) != nil }
  static func refresh() async {
    guard isEnabled, #available(iOS 26, *) else { return }
    _ = await PhotoTransferService.shared.refresh(scan: true)
  }
}

@available(iOS 26, *)
private actor PhotoTransferService {
  static let shared = PhotoTransferService()
  private let rules = PhotoTransferRules.shared
  private let outbox = PhotoOutbox(root: URL.applicationSupportDirectory.appendingPathComponent(PhotoTransferRules.shared.directory, isDirectory: true))
  private let observer = LibraryObserver()
  private var observing = false
  private var work: Task<PhotoTransferStatus, Never>?
  private var generation = UUID()
  private var needsScan = true
  private var status = PhotoTransferStatus()

  private var session: UUID? {
    UserDefaults.standard.string(forKey: PhotoTransferBackground.key).flatMap(UUID.init(uuidString:))
  }

  private func permitted() -> Bool {
    let access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    return access == .authorized || access == .limited
  }

  func enable() async -> PhotoTransferStatus {
    guard session == nil else { return await refresh(scan: true) }
    let ticket = generation
    let access = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
    guard ticket == generation, !Task.isCancelled else { return status }
    guard access == .authorized || access == .limited else {
      status.note = "請到「設定」允許 StudyBuddy 存取你要分享的照片，再點啟用。"
      return status
    }
    do {
      try outbox.clear()
      try outbox.create()
      let journal = PhotoTransferJournal(session: UUID(), started: Date())
      try outbox.save(journal)
      UserDefaults.standard.set(journal.session.uuidString, forKey: PhotoTransferBackground.key)
      generation = UUID()
      return await refresh(scan: true)
    } catch {
      status.note = error.localizedDescription
      return status
    }
  }

  func stop() -> PhotoTransferStatus {
    generation = UUID()
    work?.cancel()
    work = nil
    UserDefaults.standard.removeObject(forKey: PhotoTransferBackground.key)
    if observing { PHPhotoLibrary.shared().unregisterChangeObserver(observer); observing = false }
    status = PhotoTransferStatus()
    do { try outbox.clear() } catch { status.note = "手機暫存未清除完成。請再開啟 StudyBuddy 重試。" }
    return status
  }

  func refresh(scan: Bool) async -> PhotoTransferStatus {
    needsScan = needsScan || scan
    if let work {
      return await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
    }
    guard session != nil else {
      if FileManager.default.fileExists(atPath: outbox.root.path) { return stop() }
      return status
    }
    guard permitted() else {
      _ = stop()
      status.note = "相簿權限已關閉，照片分享已停止。"
      return status
    }
    if !observing { PHPhotoLibrary.shared().register(observer); observing = true }
    let ticket = generation
    let task = Task { await process(ticket: ticket) }
    work = task
    let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    if ticket == generation { work = nil }
    return result
  }

  private func check(_ ticket: UUID) throws {
    try Task.checkCancellation()
    guard ticket == generation, session != nil, permitted() else { throw CancellationError() }
  }

  private func allowed(_ ids: [String]) -> Set<String> {
    guard !ids.isEmpty else { return [] }
    let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
    var permitted = Set<String>()
    assets.enumerateObjects { asset, _, _ in if !asset.isHidden { permitted.insert(asset.localIdentifier) } }
    return permitted
  }

  private func publishAuthorized(_ journal: inout PhotoTransferJournal, ticket: UUID) throws {
    try check(ticket)
    guard journal.session == session else { throw ExportError.orphanedSession }
    let verifiedAt = Date()
    let visible = allowed(journal.pending.map(\.asset))
    try check(ticket)
    try outbox.reconcile(&journal, allowed: visible, validUntil: verifiedAt.addingTimeInterval(rules.consentLeaseSeconds))
  }

  private func process(ticket: UUID) async -> PhotoTransferStatus {
    do {
      try check(ticket)
      var journal = try outbox.load()
      guard journal.session == session else { throw ExportError.orphanedSession }
      let previousCount = journal.pending.count
      try publishAuthorized(&journal, ticket: ticket)
      status.enabled = true
      status.limited = PHPhotoLibrary.authorizationStatus(for: .readWrite) == .limited
      status.pending = journal.pending.count
      status.delivered = journal.delivered.count
      guard needsScan || previousCount != journal.pending.count else { return status }
      needsScan = false
      guard journal.pending.count < rules.maximumPendingPhotos else { return status }
      status.note = nil
      var bytes = journal.pending.reduce(Int64(0)) { $0 + $1.item.size }
      let pendingIDs = Set(journal.pending.map(\.asset))
      let assets = PHAsset.fetchAssets(with: .image, options: nil)
      for index in 0..<assets.count {
        if index.isMultiple(of: rules.maximumPendingPhotos) {
          await Task.yield()
          try check(ticket)
        }
        if journal.pending.count >= rules.maximumPendingPhotos || bytes >= rules.maximumPendingBytes { break }
        let asset = assets.object(at: index)
        guard let added = asset.addedDate, added >= journal.started, !asset.isHidden,
              !journal.delivered.contains(asset.localIdentifier), !pendingIDs.contains(asset.localIdentifier) else { continue }
        guard let resource = PHAssetResource.assetResources(for: asset).first(where: { $0.type == .photo }) else {
          status.note = ExportError.unreadable.localizedDescription
          continue
        }
        let budget = rules.maximumPendingBytes - bytes
        if #available(iOS 27, *), let size = resource.dataSize, Int64(size) > budget {
          if size > rules.maximumPendingBytes { status.note = ExportError.budget.localizedDescription }
          continue
        }
        let item: PhotoTransferItem
        do { item = try await prepare(resource, ticket: ticket, asset: asset.localIdentifier, budget: budget) }
        catch is CancellationError { throw CancellationError() }
        catch {
          try check(ticket)
          status.note = error.localizedDescription
          continue
        }
        do { try check(ticket) }
        catch {
          // Cancellation can arrive after the atomic move and before the journal records this UUID.
          if generation == ticket { try? FileManager.default.removeItem(at: outbox.file(item.id)) }
          throw error
        }
        journal.pending.append(.init(asset: asset.localIdentifier, item: item))
        // If a commit fails, reconcile from disk on the next pass before staging more data.
        try outbox.save(journal)
        try publishAuthorized(&journal, ticket: ticket)
        bytes = journal.pending.reduce(Int64(0)) { $0 + $1.item.size }
        status.pending = journal.pending.count
        status.delivered = journal.delivered.count
      }
    } catch is CancellationError {
      if ticket == generation {
        needsScan = true
        if !permitted() { return stop() }
      }
    } catch {
      if ticket == generation { needsScan = true; status.note = error.localizedDescription }
    }
    return status
  }

  private func prepare(_ resource: PHAssetResource, ticket: UUID, asset: String, budget: Int64) async throws -> PhotoTransferItem {
    let id = UUID()
    let temp = outbox.folder.appendingPathComponent(id.uuidString + ".part")
    defer { try? FileManager.default.removeItem(at: temp) }
    let writer = try OriginalPhotoWriter(file: temp, budget: budget)
    let (size, digest) = try await writer.copy(resource)
    try check(ticket)
    guard allowed([asset]).contains(asset) else { throw ExportError.unreadable }
    let fallback = "Photo" + (resource.contentType.preferredFilenameExtension.map { "." + $0 } ?? "")
    let original: String
    if #available(iOS 27, *) { original = resource.filename ?? fallback }
    else { original = resource.originalFilename }
    let basename = URL(fileURLWithPath: original).lastPathComponent
    let item = PhotoTransferItem(id: id, filename: basename.isEmpty ? fallback : basename, size: size, sha256: digest)
    try FileManager.default.moveItem(at: temp, to: outbox.file(id))
    return item
  }
}

struct PhotoTransferSettings: View {
  var body: some View {
    if #available(iOS 26, *) { AvailablePhotoSettings() }
    else { Section("照片傳到 Mac") { Text("照片分享需要 iOS 26 或更新版本。") } }
  }
}

@available(iOS 26, *)
private struct AvailablePhotoSettings: View {
  @Environment(\.scenePhase) private var scene
  @State private var status = PhotoTransferStatus()
  @State private var changing = false
  var body: some View {
    Section("照片傳到 Mac") {
      if status.enabled {
        Text("已傳到 Mac " + String(status.delivered) + " 張，等待接收 " + String(status.pending) + " 張。")
        if status.limited { Text("目前只分享你授權選取的照片。").font(.caption) }
        Button("檢查新照片") { Task { await update() } }
          .accessibilityIdentifier("photoTransfer.refresh")
        Button("停止分享照片") {
          Task { status = await PhotoTransferService.shared.stop() }
        }.accessibilityIdentifier("photoTransfer.disable")
      } else {
        Button("啟用照片分享") {
          changing = true
          Task {
            status = await PhotoTransferService.shared.enable()
            changing = false
          }
        }.disabled(changing).accessibilityIdentifier("photoTransfer.enable")
      }
      Text("啟用後，新拍或新存進相簿的照片原檔會傳到已配對 Mac 的「圖片／StudyBuddy」。接上 USB 並打開 StudyBuddy 可補傳。")
        .font(.caption).foregroundStyle(.secondary)
      if let note = status.note { Text(note).font(.caption) }
    }
    .task(id: scene) {
      guard scene == .active else { return }
      var scan = true
      while !Task.isCancelled {
        let next = await PhotoTransferService.shared.refresh(scan: scan)
        guard !Task.isCancelled else { return }
        status = next
        scan = false
        do { try await Task.sleep(for: .seconds(PhotoTransferRules.shared.refreshSeconds)) } catch { return }
      }
    }
  }

  private func update() async { status = await PhotoTransferService.shared.refresh(scan: true) }
}
