import AppKit
import CryptoKit
import Darwin
import SwiftUI
import UniformTypeIdentifiers

final class PhoneLink: ObservableObject {
  @Published private(set) var reactionFile: URL?
  @Published private(set) var reactionIssue: String?
  private var reactionRead: UUID?
  private let reactionKey = "StudyBuddy.phoneReactionFile"
  @Published private(set) var destination: URL?
  @Published private(set) var issue: String?
  @Published private(set) var shareWeek: Bool
  @Published private(set) var lastWritten: Date?
  private var lastScene: CompanionSnapshot.Scene?
  private var published: CompanionSnapshot?
  private let revisionKey = "StudyBuddy.phoneSnapshotRevision"
  private var needsFileRevision = false
  var currentTime: () -> Date = Date.init
  // Rebinding one output must also respect the last revocation on the others.
  private func previousRevision(recovering fileRevision: Int64? = nil) -> Int64 {
    let local = (defaults.object(forKey: revisionKey) as? NSNumber)?.int64Value ?? 0
    guard local == 0 || fileRevision != nil else { return local }
    var high = max(local, fileRevision ?? 0, published?.revision ?? 0, usb.storedRevision() ?? 0)
    if let destination, let receipt = defaults.dictionary(forKey: Self.receiptKey(destination)),
       receipt["binding"] as? String == binding.uuidString, let saved = receipt["revision"] as? NSNumber {
      high = max(high, saved.int64Value)
    }
    return high
  }

  // All publication and revocation requests enter here on the main thread before queueing I/O.
  private func nextRevision() -> Int64 {
    let previous = previousRevision()
    let epochMilliseconds = Int64(currentTime().timeIntervalSince1970 * 1_000)
    let revision = max(epochMilliseconds, previous < .max ? previous + 1 : previous)
    defaults.set(NSNumber(value: revision), forKey: revisionKey)
    return revision
  }
  var showsScene = { true }
  private let nearby = NearbyScenePeripheral()
  @Published private(set) var sharesNearby: Bool
  @Published private(set) var nearbyStatus = ""
  let usb: USBSceneShare
  @Published private(set) var sharesUSB: Bool
  @Published private(set) var sharesUsage: Bool
  @Published private(set) var sharesUsageFile: Bool
  var syncsUsage: Bool { (sharesUsage && sharesUSB) || (sharesUsageFile && destination != nil) }
  private static let usageDeviceKey = "StudyBuddy.phoneUsageDevice"
  private static let usageFileKey = "StudyBuddy.phoneUsageFileBinding"
  private var requested: CompanionSnapshot.Values?
  private var operation: BlockOperation?
  private var coordinator: NSFileCoordinator?
  private let queue: OperationQueue
  private let defaults: UserDefaults
  private let key = "StudyBuddy.phoneFolder"
  private let bindingKey = "StudyBuddy.phoneFolderBinding"
  private var binding: UUID
  init(defaults: UserDefaults = .standard, queue: OperationQueue = OperationQueue(), usb: USBSceneShare = .installed()) {
    let currentBinding = defaults.string(forKey: bindingKey).flatMap(UUID.init(uuidString:)) ?? UUID()
    binding = currentBinding
    self.usb = usb
    sharesUSB = usb.enabled
    sharesNearby = usb.enabled && NearbyScenePairing.key(for: usb) != nil
    sharesUsage = usb.device.map { defaults.string(forKey: Self.usageDeviceKey) == $0 } ?? false
    sharesUsageFile = defaults.string(forKey: Self.usageFileKey) == currentBinding.uuidString
    self.defaults = defaults
    self.queue = queue
    queue.maxConcurrentOperationCount = 1
    queue.qualityOfService = .utility
    if let path = defaults.string(forKey: reactionKey) { reactionFile = URL(fileURLWithPath: path) }
    shareWeek = defaults.bool(forKey: "StudyBuddy.phoneWeek")
    if let path = defaults.string(forKey: key) {
      let file = URL(fileURLWithPath: path)
      destination = file
      let receipt = defaults.dictionary(forKey: Self.receiptKey(file))
      needsFileRevision = receipt?["binding"] as? String != binding.uuidString
    }
    usb.onError = { [weak self] in self?.issue = $0 }
    nearby.onStatus = { [weak self] status in
      if self?.nearbyStatus != status { self?.nearbyStatus = status }
    }
  }
  func chooseReaction(_ buddy: Buddy) {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.json]
    panel.title = "選取 iPhone 分享的 StudyBuddy.mood.json"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    setReactionFile(url, buddy: buddy)
  }

  func setReactionFile(_ file: URL?, buddy: Buddy) {
    reactionRead = nil
    reactionFile = file
    reactionIssue = nil
    buddy.phoneReaction = nil
    if let file { defaults.set(file.path, forKey: reactionKey) }
    else { defaults.removeObject(forKey: reactionKey) }
    pollReaction(buddy)
  }

  func pollReaction(_ buddy: Buddy) {
    guard let file = reactionFile, reactionRead == nil else { return }
    let request = UUID()
    reactionRead = request
    DispatchQueue.global(qos: .utility).async {
      var coordinationError: NSError?
      var result: Result<PhoneReaction, Error>?
      NSFileCoordinator().coordinate(readingItemAt: file, options: [], error: &coordinationError) { url in
        result = Result { try PhoneReaction.read(url) }
      }
      let resolved = coordinationError.map { Result<PhoneReaction, Error>.failure($0) } ?? result
      DispatchQueue.main.async { [weak self, weak buddy] in
        guard let self, let buddy, self.reactionRead == request else { return }
        self.reactionRead = nil
        do {
          guard let resolved else { throw CocoaError(.fileReadUnknown) }
          let event = try resolved.get()
          guard event.occurred <= Date() else { throw CocoaError(.fileReadCorruptFile) }
          if self.reactionIssue != nil { self.reactionIssue = nil }
          if let old = buddy.phoneReaction, old.id == event.id || old.occurred > event.occurred { return }
          buddy.phoneReaction = event
        } catch {
          self.reactionIssue = "無法讀取手機表情，請確認選到情緒檔且 iCloud 已下載。"
        }
      }
    }
  }

  func choose(_ b: Buddy) {
    let panel = NSSavePanel()
    panel.title = "選擇 iPhone 能開啟的位置，例如 iCloud Drive"
    panel.nameFieldStringValue = "StudyBuddy.json"
    panel.allowedContentTypes = [.json]
    guard panel.runModal() == .OK, let file = panel.url else { return }
    connect(file, buddy: b)
  }

  func upgradePairedUSBReceiver() {
    let existing = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/LaunchAgents/org.studybuddycommunity.StudyBuddy.USBReceiver.plist")
    guard FileManager.default.fileExists(atPath: existing.path),
          let script = Bundle.main.url(forResource: "install", withExtension: "py", subdirectory: "USBRelay") else { return }
    DispatchQueue.global(qos: .utility).async { [weak self] in
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
      process.arguments = ["-B", script.path, "upgrade"]
      process.standardOutput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
      do {
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus != 0 else { return }
      } catch {}
      DispatchQueue.main.async { [weak self] in self?.issue = "USB 接收程式更新失敗。請重新開啟 StudyBuddy 再試。" }
    }
  }

  func connect(_ file: URL, buddy: Buddy) {
    cancelWrite()
    if destination?.standardizedFileURL != file.standardizedFileURL {
      revokeExport()
      binding = UUID()
      defaults.removeObject(forKey: Self.usageFileKey)
      sharesUsageFile = false
    }
    defaults.set(binding.uuidString, forKey: bindingKey)
    destination = file
    needsFileRevision = true
    lastWritten = nil
    issue = nil
    defaults.set(file.path, forKey: key)
    write(buddy, force: true)
  }
  func setWeek(_ enabled: Bool, buddy: Buddy) {
    shareWeek = enabled
    defaults.set(enabled, forKey: "StudyBuddy.phoneWeek")
    write(buddy)
  }

  func setUsage(_ enabled: Bool, buddy: Buddy) {
    guard let device = usb.device else { return }
    defaults.set(enabled ? device : nil, forKey: Self.usageDeviceKey)
    sharesUsage = enabled
    write(buddy, force: true)
  }

  func setUsageFile(_ enabled: Bool, buddy: Buddy) {
    guard destination != nil else { return }
    defaults.set(enabled ? binding.uuidString : nil, forKey: Self.usageFileKey)
    sharesUsageFile = enabled
    write(buddy, force: true)
  }

  func usageDidChange(_ usage: CompanionUsage, buddy: Buddy) {
    guard buddy.companionUsage != usage else { return }
    buddy.companionUsage = usage
    if syncsUsage { write(buddy) }
  }

  func disconnect() {
    cancelWrite()
    revokeExport()
    defaults.removeObject(forKey: bindingKey)
    defaults.removeObject(forKey: Self.usageFileKey)
    sharesUsageFile = false
    destination = nil
    needsFileRevision = false
    lastWritten = nil
    issue = nil
    defaults.removeObject(forKey: key)
  }

  private static func receiptKey(_ url: URL) -> String {
    let path = Data(url.standardizedFileURL.path.utf8)
    return "StudyBuddy.phoneExportReceipt." + Data(SHA256.hash(data: path)).base64EncodedString()
  }

  // Only a user-selected export may seed its replacement. Do not follow links, open
  // special files, accept arbitrary JSON revisions, or read an unbounded document.
  private static func revision(in file: URL) throws -> Int64? {
    let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    if descriptor < 0 {
      if errno == ENOENT { return nil }
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    defer { try? handle.close() }
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw CocoaError(.fileReadNoPermission) }
    let limit = NearbySceneWire.maximumBytes
    guard info.st_size <= limit, let data = try handle.read(upToCount: limit + 1), data.count <= limit else { return nil }
    if let snapshot = try? JSONDecoder().decode(CompanionSnapshot.self, from: data).checked() { return snapshot.revision }
    struct Removal: Decodable { let format: String; let updatedAt: Date; let revision: Int64? }
    guard let removal = try? JSONDecoder().decode(Removal.self, from: data),
          removal.format == "StudyBuddy.snapshot.unlinked.v1",
          let fields = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          Set(fields.keys).isSubset(of: ["format", "updatedAt", "revision"]) else { return nil }
    return removal.revision
  }

  private func recoverFileRevision(at file: URL, buddy: Buddy) {
    guard operation == nil else { return }
    let job = BlockOperation()
    let reader = NSFileCoordinator(filePresenter: nil)
    job.addExecutionBlock { [weak job, weak self, weak buddy] in
      guard let job, !job.isCancelled else { return }
      var systemError: NSError?
      var result: Result<Int64?, Error> = .success(nil)
      reader.coordinate(readingItemAt: file, options: [], error: &systemError) { url in
        result = Result { try Self.revision(in: url) }
      }
      if let error = systemError,
         !(error.domain == NSCocoaErrorDomain && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code)) {
        result = .failure(error)
      }
      DispatchQueue.main.async {
        guard let self, let buddy, self.operation === job, !job.isCancelled else { return }
        self.operation = nil
        self.coordinator = nil
        do {
          if let stored = try result.get() {
            guard stored > 0 && stored < Int64.max - 1 else { throw CocoaError(.fileReadCorruptFile) }
            let high = self.previousRevision(recovering: stored)
            self.defaults.set(NSNumber(value: high), forKey: self.revisionKey)
          }
          self.needsFileRevision = false
          self.write(buddy, force: true)
        } catch { self.issue = error.localizedDescription }
      }
    }
    operation = job
    coordinator = reader
    queue.addOperation(job)
  }

  private func revokeExport() {
    guard let destination else { return }
    let store = defaults
    let owner = binding.uuidString
    let marker = Self.receiptKey(destination)
    let date = currentTime()
    let revision = nextRevision()
    queue.addOperation {
      guard let receipt = store.dictionary(forKey: marker), receipt["binding"] as? String == owner,
            let size = receipt["size"] as? Int, size >= 0, size < Int.max,
            let digest = receipt["hash"] as? Data else { return }
      defer {
        if store.dictionary(forKey: marker)?["binding"] as? String == owner {
          store.removeObject(forKey: marker)
        }
      }
      var coordinationError: NSError?
      var writeFailed = false
      NSFileCoordinator().coordinate(writingItemAt: destination, options: [], error: &coordinationError) { url in
        // Mutate only the existing inode. A moved/deleted file is never recreated.
        let fd = open(url.path, O_RDWR | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_size == size,
              let bytes = try? handle.read(upToCount: size + 1), Data(SHA256.hash(data: bytes)) == digest,
              let previous = try? JSONDecoder().decode(CompanionSnapshot.self, from: bytes).checked() else { return }
        do {
          let tombstone = try JSONSerialization.data(withJSONObject: ["format": "StudyBuddy.snapshot.unlinked.v1",
                                                                      "updatedAt": max(previous.updatedAt, date).timeIntervalSinceReferenceDate, "revision": revision])
          try handle.seek(toOffset: 0)
          try handle.write(contentsOf: tombstone)
          try handle.truncate(atOffset: UInt64(tombstone.count))
          try handle.synchronize()
        } catch { writeFailed = true }
      }
      if (writeFailed || coordinationError != nil), FileManager.default.fileExists(atPath: destination.path) {
        DispatchQueue.main.async { [weak self] in self?.issue = "已停止匯出，先前的檔案暫時無法寫入解除通知。" }
      }
    }
  }

  private func cancelWrite() {
    operation?.cancel()
    coordinator?.cancel()
    requested = nil
    operation = nil
    coordinator = nil
  }

  func setNearby(_ enabled: Bool, buddy: Buddy) {
    do {
      guard !enabled || sharesUSB else { throw CocoaError(.fileWriteNoPermission) }
      try NearbyScenePairing.setEnabled(enabled, for: usb)
      sharesNearby = enabled
      issue = nil
      if enabled { write(buddy, force: true) } else { nearby.stop() }
    } catch { issue = "無法變更附近同步。" + error.localizedDescription }
  }

  func setUSB(_ enabled: Bool, buddy: Buddy) {
    do {
      if !enabled && sharesNearby {
        nearby.stop()
        try NearbyScenePairing.setEnabled(false, for: usb)
        sharesNearby = false
      }
      // Read the old binding's watermark before changing consent, including a pending unlink.
      let revision = nextRevision()
      try usb.setEnabled(enabled, at: currentTime(), revision: revision)
      sharesUSB = usb.enabled
      issue = nil
      if enabled { write(buddy, force: true) }
    } catch { issue = error.localizedDescription }
  }

  func write(_ buddy: Buddy, force: Bool = false) {
    guard destination != nil || sharesUSB else { return }
    if needsFileRevision, let destination {
      recoverFileRevision(at: destination, buddy: buddy)
      if !sharesUSB { return }
    }
    let now = currentTime()
    var values = buddy.phoneValues(shareWeek: shareWeek, on: now)
    lastScene = showsScene() ? buddy.phoneScene(at: now, previous: lastScene) : nil
    values.scene = lastScene
    // Keep one monotonic revision across outputs, but authorize each destination independently.
    values.usage = syncsUsage ? buddy.companionUsage : nil
    let snapshot: CompanionSnapshot
    if let published, !force, published.values == values {
      snapshot = published
    } else {
      snapshot = CompanionSnapshot(format: CompanionSnapshot.identifier, updatedAt: now, values: values, revision: nextRevision())
      published = snapshot
    }
    var pairedSnapshot = snapshot
    if !sharesUSB || !sharesUsage { pairedSnapshot.values.usage = nil }
    usb.write(pairedSnapshot, force: force)
    if sharesNearby {
      if sharesUSB, let key = NearbyScenePairing.key(for: usb) {
        nearby.update(pairedSnapshot, key: key)
      } else {
        nearby.stop()
        sharesNearby = false
      }
    }
    guard let destination, !needsFileRevision else { return }
    var export = snapshot
    if !sharesUsageFile { export.values.usage = nil }
    let fileSnapshot = export
    guard force || requested != fileSnapshot.values else { return }
    cancelWrite()
    requested = fileSnapshot.values
    let owner = binding.uuidString
    defaults.set(owner, forKey: bindingKey)
    let store = defaults
    let marker = Self.receiptKey(destination)
    let job = BlockOperation()
    let fileCoordinator = NSFileCoordinator(filePresenter: nil)
    job.addExecutionBlock { [weak job, weak self] in
      guard let job, !job.isCancelled else { return }
      var systemError: NSError?
      var writeError: Error?
      fileCoordinator.coordinate(writingItemAt: destination, options: .forReplacing, error: &systemError) { file in
        guard !job.isCancelled else { return }
        do {
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
          let bytes = try encoder.encode(fileSnapshot)
          try bytes.write(to: file, options: .atomic)
          var receipt: [String: Any] = ["binding": owner, "size": bytes.count, "hash": Data(SHA256.hash(data: bytes))]
          receipt["revision"] = fileSnapshot.revision
          store.set(receipt, forKey: marker)
        } catch { writeError = error }
      }
      let failure = systemError?.localizedDescription ?? writeError?.localizedDescription
      DispatchQueue.main.async { [weak self] in
        guard let self, self.operation === job, !job.isCancelled else { return }
        self.operation = nil
        self.coordinator = nil
        self.issue = failure
        if failure == nil { self.lastWritten = Date() }
        else { self.requested = nil }
      }
    }
    operation = job
    coordinator = fileCoordinator
    queue.addOperation(job)
  }
}

struct PhoneLinkView: View {
  @ObservedObject var link: PhoneLink
  let buddy: Buddy
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Label("iPhone 小工具", systemImage: "iphone").font(.title2.bold())
      Text("已配對的 iPhone 可透過 USB 接收狀態。若使用 iCloud Drive，請在 iPhone 選取同一份狀態檔。小工具會在 iOS 安排更新時讀取。")
      Text("分享桌寵當下動作、穿搭、節日擺設及健康數值。").font(.callout).foregroundStyle(.secondary)
      if link.usb.device != nil {
        Toggle("也將角色狀態分享給已綁定的 USB iPhone", isOn: Binding(
          get: { link.sharesUSB }, set: { link.setUSB($0, buddy: buddy) }
        ))
      }
      if link.sharesUSB {
        Toggle("同步 AI 用量到配對的 iPhone", isOn: Binding(
          get: { link.sharesUsage }, set: { link.setUsage($0, buddy: buddy) }
        ))
        Toggle("附近自動更新（藍牙）", isOn: Binding(
          get: { link.sharesNearby }, set: { link.setNearby($0, buddy: buddy) }
        ))
        if link.sharesNearby {
          Text(link.nearbyStatus.isEmpty ? "首次請用 USB 連接這台 iPhone，再在手機的 StudyBuddy 啟用附近同步。" : link.nearbyStatus)
            .font(.caption).foregroundStyle(.secondary)
        }
      }
      Toggle("也分享本週陪讀、待辦、健身與收成總數", isOn: Binding(
        get: { link.shareWeek }, set: { link.setWeek($0, buddy: buddy) }
      ))
      if let path = link.destination?.path {
        Text(path).font(.caption).textSelection(.enabled)
        Toggle("在這份狀態檔附上 AI 用量", isOn: Binding(
          get: { link.sharesUsageFile }, set: { link.setUsageFile($0, buddy: buddy) }
        )).help("能讀取這份檔案的人也能看到額度。若要透過 iCloud 同步，請使用私人資料夾。")
      }
      if let date = link.lastWritten { Text("最近成功寫入 " + date.formatted(date: .abbreviated, time: .standard)).font(.caption) }
      if let issue = link.issue { Text(issue).foregroundStyle(.red) }
      HStack {
        Button(link.destination == nil ? "選擇狀態檔位置…" : "更換位置…") { link.choose(buddy) }
        if link.destination != nil {
          Button("立即寫入") { link.write(buddy, force: true) }
          Button("停止更新") { link.disconnect() }
        }
      }
      Divider()
      Text("手機分心表情").font(.headline)
      Text("iPhone 在離開所選 App 後分享表情，桌寵會同步露出生氣或沒精神的臉。").font(.caption)
      HStack {
        Button(link.reactionFile == nil ? "連結手機情緒檔…" : "更換情緒檔…") { link.chooseReaction(buddy) }
        if link.reactionFile != nil { Button("停止接收") { link.setReactionFile(nil, buddy: buddy) } }
      }
      if let file = link.reactionFile { Text(file.lastPathComponent).font(.caption) }
      if let issue = link.reactionIssue { Text(issue).font(.caption).foregroundStyle(.red) }
    }.padding(18).frame(width: 410)
  }
}
