import Foundation
import WidgetKit

struct PhoneRules: Decodable {
  struct Posture: Decodable {
    let cacheBytes: Int
    let maxTorsoNarrowing, maxSlouch, maxEarDrop: Double
  }
  let posture: Posture
  struct PhotoRefresh: Decodable { let backgroundRefreshMinutes: Int }
  let photoTransfer: PhotoRefresh
  var group: String
  var defaultMinutes: Int
  var thresholds: [Int]
  var angrySeconds, tiredSeconds: TimeInterval
  var reactionFilename: String
  var usbExportDirectory: String
  var snapshotFilename: String
  var snapshotTimeoutSeconds: Double
  var maximumSnapshotBytes: Int
  var widgetRefreshMinutes, classroomWidgetRefreshMinutes, foregroundRefreshSeconds: Int
  var usageWidgetRenewMinutes: Int
  var widgetBakeReplaySeconds, nearbyRetrySeconds, nearbyHandshakeSeconds: TimeInterval
  var nearbyUnverifiedRetrySeconds, nearbyTraceLifetimeSeconds: TimeInterval
  var nearbyTraceCapacity: Int
  static let shared: Self = {
    guard let url = Bundle.main.url(forResource: "config", withExtension: "json"),
          let data = try? Data(contentsOf: url), let rules = try? JSONDecoder().decode(Self.self, from: data),
          rules.thresholds.contains(rules.defaultMinutes), rules.thresholds.allSatisfy({ $0 > 0 }),
          rules.angrySeconds > 0, rules.tiredSeconds > 0, rules.angrySeconds + rules.tiredSeconds <= 86400,
          rules.maximumSnapshotBytes > 0, rules.snapshotTimeoutSeconds > 0,
          rules.nearbyRetrySeconds > 0, rules.nearbyHandshakeSeconds > 0,
          rules.nearbyTraceCapacity > 0, rules.nearbyTraceLifetimeSeconds > 0, rules.nearbyUnverifiedRetrySeconds >= rules.nearbyRetrySeconds,
          rules.widgetBakeReplaySeconds.isFinite, (1...3600).contains(rules.widgetBakeReplaySeconds),
          rules.usageWidgetRenewMinutes > 0, rules.usageWidgetRenewMinutes < rules.widgetRefreshMinutes,
          !rules.snapshotFilename.isEmpty, rules.snapshotFilename == (rules.snapshotFilename as NSString).lastPathComponent, rules.widgetRefreshMinutes > 0, rules.classroomWidgetRefreshMinutes > 0, rules.foregroundRefreshSeconds > 0 else { preconditionFailure("Missing bundled phone configuration") }
    return rules
  }()
}

extension CompanionUsage {
  static var widgetFreshness: TimeInterval { TimeInterval(PhoneRules.shared.widgetRefreshMinutes) * 60 }
  private static var renewalInterval: TimeInterval { TimeInterval(PhoneRules.shared.usageWidgetRenewMinutes) * 60 }

  private func visibleCheck(for kind: Kind, at now: Date) -> Date? {
    guard window(for: kind, at: now)?.isCurrent(at: now) == true else { return nil }
    return checkedAt(for: kind)
  }

  // A file or USB widget must ask to read again before its installed entry ages out.
  func nextWidgetRenewal(after now: Date) -> Date? {
    Kind.allCases.compactMap { kind -> Date? in
      guard let check = visibleCheck(for: kind, at: now) else { return nil }
      let expires = check.addingTimeInterval(Self.widgetFreshness)
      guard expires > now else { return nil }
      let renewal = check.addingTimeInterval(Self.renewalInterval)
      if renewal > now { return renewal }
      // A read just returned the same old sample. Avoid an immediate retry loop.
      return min(now.addingTimeInterval(Self.renewalInterval), expires)
    }.min()
  }

  // Compare against the last requested display, not the latest received packet.
  func renewsWidget(since displayed: Self, at now: Date) -> Bool {
    Kind.allCases.contains { kind in
      guard let new = visibleCheck(for: kind, at: now), let old = displayed.checkedAt(for: kind) else { return false }
      // A newer accepted revision can carry a corrected Mac wall clock.
      if new < old { return true }
      return new > old && now.timeIntervalSince(new) < Self.widgetFreshness
        && now.timeIntervalSince(old) >= Self.renewalInterval
    }
  }
}

enum PhoneStore {
  #if STUDYBUDDY_PERSONAL
  static let defaults = UserDefaults.standard
  #else
  static let defaults = UserDefaults(suiteName: PhoneRules.shared.group)!
  #endif

  private static func data(for key: String) -> Data? {
    #if STUDYBUDDY_PERSONAL
    return PocketKeychain.data(for: key)
    #else
    return defaults.data(forKey: key)
    #endif
  }

  static func put(_ data: Data?, for key: String) throws {
    #if STUDYBUDDY_PERSONAL
    try PocketKeychain.put(data, for: key)
    #else
    defaults.set(data, forKey: key)
    #endif
  }
  static let widget = "StudyBuddyPocket"
  private struct Link: Codable, Equatable {
    enum Source: String, Codable { case usb, file, disabled }
    var source: Source
    var generation: UUID?
    var bookmark: Data?
  }
  private struct RenewedBookmark: Codable { let generation: UUID; let bookmark: Data }
  private struct Cache: Codable {
    var generation: UUID?
    var updatedAt: Date
    var pet: CompanionSnapshot?
    var revocationRevision: Int64? = nil
    var revision: Int64? { pet?.revision ?? revocationRevision }

    func outranks(_ other: Self) -> Bool {
      let order = CompanionSnapshot.compare(revision: revision, date: updatedAt, to: other.revision, at: other.updatedAt)
      if order != .orderedSame { return order == .orderedDescending }
      guard let pet else { return other.pet != nil }
      guard let previous = other.pet, updatedAt == other.updatedAt else { return false }
      return pet.values.lastBake != nil && previous.values.lastBake == nil
    }
  }
  private struct Envelope: Decodable { let format: String; let updatedAt: Date; let revision: Int64? }
  private static var link: Link {
    guard let bytes = data(for: "sceneLink") else { return Link(source: .usb) }
    return (try? JSONDecoder().decode(Link.self, from: bytes)) ?? Link(source: .disabled)
  }
  private static var isWidget: Bool {
    (Bundle.main.infoDictionary?["NSExtension"] as? [String: Any])?["NSExtensionPointIdentifier"] as? String
      == "com.apple.widgetkit-extension"
  }
  private static var cacheKey: String { isWidget ? "sceneWidgetCache" : "scenePhoneCache" }
  private static func cache(for selected: Link) -> Cache? {
    guard selected.source != .disabled else { return nil }
    // Each process owns its slot. A late phone write cannot replace a newer widget read.
    let candidates: [Cache] = ["scenePhoneCache", "sceneWidgetCache", "sceneNearbyCache"].compactMap { key in
      guard let bytes = data(for: key), let entry = try? JSONDecoder().decode(Cache.self, from: bytes),
            entry.generation == selected.generation else { return nil }
      if let pet = entry.pet, (try? pet.checked()) == nil { return nil }
      return entry
    }
    if let newest = candidates.max(by: { $1.outranks($0) }) { return newest }
    if selected.generation == nil, let bytes = data(for: "snapshot"),
       let old = try? JSONDecoder().decode(CompanionSnapshot.self, from: bytes).checked() {
      return Cache(generation: nil, updatedAt: old.updatedAt, pet: old)
    }
    return nil
  }
  static var snapshot: CompanionSnapshot? { cache(for: link)?.pet }
  static var sceneLinked: Bool { link.source != .disabled }
  static var usesUSB: Bool { link.source == .usb }

  // Migrate a file picked on an older iPhone app into the app/widget's shared storage.
  static func migrateSceneLink() throws {
    guard let old = UserDefaults.standard.data(forKey: "snapshotBookmark") else { return }
    if data(for: "sceneLink") == nil {
      let selected = Link(source: .file, generation: UUID(), bookmark: old)
      if let previous = snapshot {
        try put(JSONEncoder().encode(Cache(generation: selected.generation, updatedAt: previous.updatedAt, pet: previous)), for: cacheKey)
      }
      try put(JSONEncoder().encode(selected), for: "sceneLink")
    }
    UserDefaults.standard.removeObject(forKey: "snapshotBookmark")
  }

  @MainActor private static var selectionRequest = UUID()
  @MainActor static func selectUSB(_ enabled: Bool) throws {
    selectionRequest = UUID()
    try put(JSONEncoder().encode(Link(source: enabled ? .usb : .disabled, generation: UUID())), for: "sceneLink")
    UserDefaults.standard.removeObject(forKey: "snapshotBookmark")
    try put(nil, for: "snapshot")
    try put(nil, for: "renewedSceneBookmark")
    try clearNearby()
    if !enabled {
      try put(nil, for: "scenePhoneCache")
      try put(nil, for: "sceneWidgetCache")
    }
    WidgetCenter.shared.reloadTimelines(ofKind: widget)
  }

  private static func read(_ url: URL, selection: Link, coordinated: Bool) throws -> Cache {
    func decode(_ fileURL: URL) throws -> Cache {
      let file = try FileHandle(forReadingFrom: fileURL)
      defer { try? file.close() }
      let limit = PhoneRules.shared.maximumSnapshotBytes
      let bytes = try file.read(upToCount: limit + 1) ?? Data()
      guard bytes.count <= limit else { throw CocoaError(.fileReadTooLarge) }
      let envelope = try JSONDecoder().decode(Envelope.self, from: bytes)
      if envelope.format == "StudyBuddy.snapshot.unlinked.v1" {
        guard envelope.revision.map({ $0 > 0 }) != false else { throw CocoaError(.fileReadCorruptFile) }
        return Cache(generation: selection.generation, updatedAt: envelope.updatedAt, pet: nil, revocationRevision: envelope.revision)
      }
      let pet = try JSONDecoder().decode(CompanionSnapshot.self, from: bytes).checked()
      return Cache(generation: selection.generation, updatedAt: pet.updatedAt, pet: pet)
    }
    guard coordinated else { return try decode(url) }
    var coordError: NSError?
    var result: Result<Cache, Error>?
    NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordError) { file in
      result = Result { try decode(file) }
    }
    if let coordError { throw coordError }
    guard let result else { throw CocoaError(.fileReadUnknown) }
    return try result.get()
  }

  private final class ReadCompletion<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    init(_ continuation: CheckedContinuation<T, Error>) { self.continuation = continuation }
    func finish(_ result: Result<T, Error>) {
      lock.lock()
      let target = continuation
      continuation = nil
      lock.unlock()
      target?.resume(with: result)
    }
  }
  private static let slots = DispatchSemaphore(value: 2)
  private static func bounded<T>(_ operation: @escaping () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
      guard slots.wait(timeout: .now()) == .success else {
        continuation.resume(throwing: CocoaError(.fileReadUnknown)); return
      }
      let result = ReadCompletion(continuation)
      DispatchQueue.global(qos: .utility).async {
        defer { slots.signal() }
        result.finish(Result { try operation() })
      }
      DispatchQueue.global().asyncAfter(deadline: .now() + PhoneRules.shared.snapshotTimeoutSeconds) {
        result.finish(.failure(URLError(.timedOut)))
      }
    }
  }

  @MainActor static func selectFile(_ url: URL) async throws {
    let previous = link
    let newID = UUID()
    selectionRequest = newID
    let (selection, entry) = try await bounded {
      let scoped = url.startAccessingSecurityScopedResource()
      defer { if scoped { url.stopAccessingSecurityScopedResource() } }
      let bytes = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
      let next = Link(source: .file, generation: newID, bookmark: bytes)
      let entry = try read(url, selection: next, coordinated: true)
      guard entry.pet != nil else { throw CocoaError(.fileReadCorruptFile) }
      return (next, entry)
    }
    guard selectionRequest == newID, previous == link else { return }
    try put(JSONEncoder().encode(entry), for: cacheKey)
    try put(JSONEncoder().encode(selection), for: "sceneLink")
    try clearNearby()
    WidgetCenter.shared.reloadTimelines(ofKind: widget)
  }

  @MainActor static func latestSnapshot() async -> CompanionSnapshot? {
    do { return try await refreshScene() }
    catch { return snapshot }
  }

  @MainActor static func refreshScene() async throws -> CompanionSnapshot? {
    let selected = link
    guard selected.source != .disabled else { return nil }
    var bookmark = selected.bookmark
    if let raw = data(for: "renewedSceneBookmark"),
       let refreshed = try? JSONDecoder().decode(RenewedBookmark.self, from: raw),
       refreshed.generation == selected.generation { bookmark = refreshed.bookmark }
    let (next, refreshedBookmark): (Cache, Data?) = try await bounded {
      if let bytes = bookmark, selected.source == .file {
        var stale = false
        let url = try URL(resolvingBookmarkData: bytes, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let entry = try read(url, selection: selected, coordinated: true)
        let renewed = stale ? try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil) : nil
        return (entry, renewed)
      }
      guard selected.source == .usb else { throw CocoaError(.fileReadUnknown) }
      let path = try FileManager.default.url(for: .libraryDirectory, in: .userDomainMask,
                                              appropriateFor: nil, create: false)
      return (try read(path.appendingPathComponent(PhoneRules.shared.snapshotFilename), selection: selected, coordinated: false), nil)
    }
    guard selected == link else { return snapshot }
    if isWidget, selected.source == .usb {
      let url = URL.libraryDirectory.appendingPathComponent("StudyBuddy.snapshot-receipt.json")
      let receipt = try? JSONEncoder().encode(["updatedAt": next.updatedAt])
      if let receipt, (try? Data(contentsOf: url)) != receipt {
        try? receipt.write(to: url, options: .atomic)
      }
    }
    if let refreshedBookmark, let generation = selected.generation {
      // Only the phone changes the authoritative link. A late widget bookmark cannot undo unlink.
      try? put(JSONEncoder().encode(RenewedBookmark(generation: generation, bookmark: refreshedBookmark)), for: "renewedSceneBookmark")
    }
    return try save(next, for: selected, key: cacheKey)?.pet
  }

  private static func save(_ next: Cache, for selected: Link, key: String) throws -> Cache? {
    guard selected == link else { return nil }
    var winner = next
    if let previous = cache(for: selected) {
      guard next.outranks(previous) else { return previous }
      if next.revision == previous.revision, next.updatedAt == previous.updatedAt, var cached = previous.pet, let memory = next.pet?.values.lastBake {
        // Earlier app versions cached the same snapshot without its optional baking history.
        cached.values.lastBake = memory
        winner.pet = cached
      }
    }
    try put(JSONEncoder().encode(winner), for: key)
    return selected == link ? winner : nil
  }

  struct NearbySelection: Equatable {
    fileprivate let generation: UUID?
  }
  static var nearbySelection: NearbySelection? {
    let current = link
    guard current.source == .usb, UserDefaults.standard.bool(forKey: "nearbySceneEnabled") else { return nil }
    return NearbySelection(generation: current.generation)
  }

  @MainActor private static var lastNearbyReload: CompanionSnapshot?
  @MainActor private static var lastNearbyReloadAt: Date?

  @MainActor static func clearNearby() throws {
    lastNearbyReload = nil
    lastNearbyReloadAt = nil
    try put(nil, for: "sceneNearbyCache")
  }

  @MainActor static func receiveNearby(_ snapshot: CompanionSnapshot, selection: NearbySelection,
                                       at now: Date = Date()) throws -> Bool {
    let selected = link
    guard nearbySelection == selection else { return false }
    let checked = try snapshot.checked()
    let next = Cache(generation: selection.generation, updatedAt: checked.updatedAt, pet: checked)
    let lastObserved = cache(for: selected)?.pet
    guard let accepted = try save(next, for: selected, key: "sceneNearbyCache")?.pet,
          accepted == checked else { return false }
    if let previous = lastNearbyReload {
      guard previous != accepted else { return false }
      let old = previous.values, new = accepted.values
      let interval = TimeInterval(PhoneRules.shared.widgetRefreshMinutes) * 60
      let coalesceMinutes = lastNearbyReloadAt.map { (0..<interval).contains(now.timeIntervalSince($0)) } == true
      let renewsUsage = old.usage.map { new.usage?.renewsWidget(since: $0, at: now) == true } ?? false
      var sameWeekMinutes = old.week?.minutes == new.week?.minutes
      if coalesceMinutes, let before = old.week, let after = new.week,
         before.startsOn == after.startsOn, before.minutes <= after.minutes { sameWeekMinutes = true }
      if old.stage == new.stage && (old.sick ?? false) == (new.sick ?? false) &&
         old.thinness == new.thinness && old.sets == new.sets && old.lastBake == new.lastBake &&
         old.usage?.chatGPT == new.usage?.chatGPT && old.usage?.claude == new.usage?.claude &&
         !renewsUsage &&
         sameWeekMinutes && old.week?.tasks == new.week?.tasks &&
         sameWidgetTimeline(old.scene, new.scene, at: now, coalesceMinutes: coalesceMinutes, lastObserved: lastObserved?.values.scene) { return false }
    }
    lastNearbyReload = accepted
    lastNearbyReloadAt = now
    WidgetCenter.shared.reloadTimelines(ofKind: widget)
    return true
  }

  private static func sameWidgetTimeline(_ previous: CompanionSnapshot.Scene?, _ next: CompanionSnapshot.Scene?,
                                         at now: Date, coalesceMinutes: Bool, lastObserved: CompanionSnapshot.Scene?) -> Bool {
    var before = previous?.frames.filter { $0.endsAt > now } ?? []
    let after = next?.frames.filter { $0.endsAt > now } ?? []
    // Compare against the last requested artwork even after its *own* timeline ran out.
    // Only do this for uninterrupted observations. A return after a genuine gap gets a reload.
    if before.isEmpty, coalesceMinutes, let old = previous?.frames.last, old.renewable == true,
       let last = lastObserved?.frames.last, last.renewable == true,
       let current = after.first, current.renewable == true, current.startsAt <= now, after.count == 1,
       current.startsAt <= last.endsAt {
      before = [old]
    }
    guard before.count == after.count else { return false }
    for (a, b) in zip(before, after) {
      let old = visibleFrame(a, at: now)
      var new = visibleFrame(b, at: now)
      if coalesceMinutes, let beforeMinutes = old.studyMinutes, let afterMinutes = new.studyMinutes,
         afterMinutes >= beforeMinutes { new.studyMinutes = beforeMinutes }
      // An ongoing posture's renewed lease can use the existing timeline until it expires.
      // Future transitions and scheduled finishes (e.g. baking) must keep their actual times.
      if before.count == 1, b.startsAt <= now, b.endsAt >= a.endsAt,
         (a.renewable == true && b.renewable == true || [.idle, .walk, .study, .sleep, .sick].contains(b.action)) {
        new.endsAt = old.endsAt
      }
      if old != new { return false }
    }
    return true
  }

  private static func visibleFrame(_ input: CompanionSnapshot.Scene.Frame,
                                   at now: Date) -> CompanionSnapshot.Scene.Frame {
    var frame = input
    if frame.startsAt <= now { frame.startsAt = .distantPast }
    frame.activity = nil
    if frame.action != .study { frame.studyMinutes = nil }
    let visibleFrom = max(now, input.startsAt)
    if let until = frame.heartUntil, until <= visibleFrom { frame.heartUntil = nil }
    if frame.tasteUntil.map({ $0 > visibleFrom }) != true {
      frame.tasteTitle = nil; frame.tasteSymbol = nil; frame.tasteUntil = nil
    }
    switch frame.action {
    case .hobby, .workout, .lounge, .brush, .washFace, .shower:
      frame.dishes = []
      frame.meal = nil
    default:
      if frame.dishes.isEmpty && frame.action != .eat { frame.meal = nil }
    }
    return frame
  }

  struct BakeReplay: Codable {
    let bakeID: String
    let generation: UUID?
    let startedAt, endsAt: Date

    func applies(to snapshot: CompanionSnapshot?, at date: Date) -> Bool {
      guard let memory = snapshot?.values.lastBake else { return false }
      return memory.widgetID == bakeID && date >= startedAt && date < endsAt
    }
  }

  private static func bakeReplayKey(wide: Bool) -> String {
    wide ? "widgetBakeReplay.medium" : "widgetBakeReplay.small"
  }

  static func bakeReplay(wide: Bool) -> BakeReplay? {
    let selected = link
    guard selected.source != .disabled, let bytes = data(for: bakeReplayKey(wide: wide)),
          let state = try? JSONDecoder().decode(BakeReplay.self, from: bytes),
          state.generation == selected.generation, state.endsAt > state.startedAt else { return nil }
    return state
  }

  static func showBake(_ id: String, wide: Bool, at now: Date) throws {
    let selected = link
    guard let memory = cache(for: selected)?.pet?.values.lastBake, memory.widgetID == id else { return }
    let replay = BakeReplay(bakeID: id, generation: selected.generation, startedAt: now,
                            endsAt: now.addingTimeInterval(PhoneRules.shared.widgetBakeReplaySeconds))
    try put(JSONEncoder().encode(replay), for: bakeReplayKey(wide: wide))
  }

  static func endBakeReplay(wide: Bool) throws {
    try put(nil, for: bakeReplayKey(wide: wide))
  }

  static var reaction: PhoneReaction? {
    guard let data = data(for: "exitReaction") else { return nil }
    return try? JSONDecoder().decode(PhoneReaction.self, from: data).checked()
  }
  static var minutes: Int {
    defaults.object(forKey: "minutes") as? Int ?? PhoneRules.shared.defaultMinutes
  }
  static var hit: Date? { defaults.object(forKey: "hit") as? Date }
}


extension CompanionSnapshot.BakeMemory {
  var widgetID: String {
    String(frame.startsAt.timeIntervalSinceReferenceDate.bitPattern, radix: 16) + "|" + title
  }
}
