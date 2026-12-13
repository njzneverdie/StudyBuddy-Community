import Combine
import Foundation
#if os(iOS) && !STUDYBUDDY_PERSONAL
import WidgetKit
#endif

#if !STUDYBUDDY_PERSONAL
@MainActor
final class ClassroomWidgetPushRegistration {
  var didResolve: (() -> Void)?
  private let subscription: ClassroomWidgetSubscription
  private let readToken: () async -> String?
  private var lastMarker: Int?
  private var enrollment: ClassroomWidgetEnrollment?
  private var lookup: Task<Void, Never>?

  init(subscription: ClassroomWidgetSubscription, readToken: @escaping () async -> String?) {
    self.subscription = subscription
    self.readToken = readToken
  }

  #if os(iOS)
  convenience init() {
    self.init(subscription: .shared, readToken: {
      guard #available(iOS 26.0, *), let kinds = try? await WidgetCenter.shared.currentConfigurations().map(\.kind) else { return nil }
      guard kinds.contains(PhoneStore.widget) || kinds.contains(ClassroomWidgetStore.kind) else { return "" }
      let info = await WidgetCenter.shared.currentPushInfo
      guard let data = info?.token, !data.isEmpty else { return nil }
      return data.map { String(format: "%02x", $0) }.joined()
    })
  }
  #endif

  func invalidate() {
    lookup?.cancel()
    lookup = nil
    enrollment = nil
  }

  // Keep the token in this process only. A failed lookup leaves the field absent
  // and the next heartbeat retries without delaying presence or a pending leave.
  func current() -> ClassroomWidgetEnrollment? {
    guard #available(iOS 26.0, *) else { return nil }
    guard let latest = subscription.version else { return nil }
    if lastMarker != latest {
      invalidate()
      lastMarker = latest
    }
    if lookup == nil && enrollment == nil {
      lookup = Task {
        let token = await readToken()
        guard !Task.isCancelled else { return }
        lookup = nil
        guard let token, let resolved = subscription.record(token, expectedVersion: latest) else { return }
        enrollment = resolved
        lastMarker = resolved.version
        didResolve?()
      }
    }
    return enrollment
  }
}
#endif

private struct ClassroomMembership: Codable {
  let address: ClassroomAddress
  let credential: String
  let name: String
  var sequence: Int
  var pending: ClassroomAction?
  var isAway: Bool
  // Older journals have no confirmed value until their next authoritative roster arrives.
  var confirmedProfile: ClassroomProfile?
  var pendingProfile: ClassroomProfile?

  init(address: ClassroomAddress, name: String) {
    self.address = address
    self.name = name
    self.credential = (UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "")
    sequence = 1
    pending = .join
    isAway = false
  }

  mutating func record(_ action: ClassroomAction) {
    sequence += 1
    pending = action
  }

  func request(_ memberID: UUID, profile: ClassroomProfile? = nil) -> ClassroomRequest {
    let action = pending ?? .poll
    var request = ClassroomRequest(code: address.code, memberID: memberID, credential: credential,
                            name: action == .join ? name : nil, action: action, sequence: sequence)
    if action == .join || action == .profile { request.profile = profile }
    return request
  }
}

private struct ClassroomPhoneJournal: Codable {
  let deviceID: UUID
  var membership: ClassroomMembership?
  // A leave made offline is delivered independently of the next classroom the user joins.
  var departures: [ClassroomMembership]
  var lastName: String
  var profile: ClassroomProfile? = nil
  var invitationCode: String? = nil

  static func read(_ url: URL) throws -> Self {
    if !FileManager.default.fileExists(atPath: url.path) {
      return Self(deviceID: UUID(), membership: nil, departures: [], lastName: "")
    }
    return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
  }

  func save(_ url: URL) throws {
    var directory = url.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
    var flags = URLResourceValues()
    flags.isExcludedFromBackup = true
    try directory.setResourceValues(flags)
    try JSONEncoder().encode(self).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }
}

@MainActor
final class ClassroomPhoneClient: ObservableObject {
  @Published var entry = ""
  @Published var nickname = ""
  @Published private(set) var seats: [ClassroomSeat] = []
  @Published private(set) var message = ""
  @Published private(set) var working = false
  @Published private var journal: ClassroomPhoneJournal?
  typealias Exchange = (ClassroomRequest, ClassroomAddress) async throws -> ClassroomResponse
  private let exchange: Exchange
  private let url: URL
  private let publishesWidgets: Bool
  #if os(iOS) && !STUDYBUDDY_PERSONAL
  private let widgetPush: ClassroomWidgetPushRegistration
  #endif
  private var foreground = false
  private var needsEnrollmentPoll = false
  private var request: Task<Void, Never>?
  private var departing: Task<Void, Never>?
  private var polling: Task<Void, Never>?
  private var requestGeneration = UUID()
  private var departureGeneration = UUID()
  private var lastDeparture: String?
  private var invitationWhileLocked: String?

  init(storageURL: URL? = nil, exchange: Exchange? = nil) {
    #if os(iOS) && !STUDYBUDDY_PERSONAL
    let widgetPush = ClassroomWidgetPushRegistration()
    self.widgetPush = widgetPush
    #endif
    if let exchange { self.exchange = exchange } else {
      let transport = ClassroomTransport()
      self.exchange = { request, address in
        #if os(iOS) && !STUDYBUDDY_PERSONAL
        if #available(iOS 26.0, *), address.remoteURL == nil, request.action == .join || request.action == .poll {
          return try await transport.send(request, to: address, enrollment: widgetPush.current())
        }
        #endif
        return try await transport.send(request, to: address)
      }
    }
    publishesWidgets = storageURL == nil
    url = storageURL ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Classroom", isDirectory: true).appendingPathComponent("membership.json")
    load()
    #if os(iOS) && !STUDYBUDDY_PERSONAL
    if publishesWidgets {
      widgetPush.didResolve = { [weak self] in
        guard let self, self.foreground, let member = self.journal?.membership,
              member.address.remoteURL == nil else { return }
        self.needsEnrollmentPoll = true
        self.syncPresence()
      }
    }
    #endif
  }

  var isAvailable: Bool { journal != nil }
  var currentCode: String? { journal?.membership?.address.code }
  struct SwitchInvitation: Hashable {
    let current: String
    let invited: String
  }
  var switchInvitation: SwitchInvitation? {
    guard ClassroomRules.shared.hasDirectory, let current = currentCode, let invited = journal?.invitationCode, invited != current else { return nil }
    return SwitchInvitation(current: current, invited: invited)
  }
  var memberID: UUID? { journal?.deviceID }
  var joining: Bool { journal?.membership?.pending == .join }
  var isAway: Bool { journal?.membership?.isAway == true }
  var pendingChange: Bool { journal?.membership?.pending != nil }
  var hasDepartures: Bool { journal?.departures.isEmpty == false }
  var actionTitle: String { isAway ? "回到座位" : "暫時離開" }
  var canJoin: Bool {
    ClassroomAddress(input: entry)?.isReachableByConfiguration == true
      && !nickname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  var canEditProfile: Bool {
    guard journal != nil else { return false }
    let action = journal?.membership?.pending
    return action == nil || action == .profile
  }

  func profile(at now: Date = Date()) -> ClassroomProfile {
    if let seat = journal?.membership {
      if seat.pending == .profile, let draft = seat.pendingProfile { return draft.visible(at: now) }
      if seat.pending != .profile, seat.pending != .join, let confirmed = seat.confirmedProfile { return confirmed.visible(at: now) }
    }
    return (journal?.profile ?? ClassroomProfile()).visible(at: now)
  }

  @discardableResult
  func saveProfile(look: ClassroomLook, text: String, done: Bool, at now: Date = Date(), calendar: Calendar = .current) -> Bool {
    guard var record = journal, canEditProfile else { return false }
    let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let limit = ClassroomRules.shared.maxGoalLength
    guard ClassroomRules.shared.furOptions.contains(look.fur), ClassroomRules.shared.outfitOptions.contains(look.outfit) else { return false }
    guard cleaned.count <= limit, cleaned.utf8.count <= limit * 16,
          !cleaned.unicodeScalars.contains(where: { $0.properties.generalCategory == .control || $0.properties.generalCategory == .lineSeparator || $0.properties.generalCategory == .paragraphSeparator }) else {
      message = "今日目標最多 " + String(limit) + " 字，請寫在同一行。"
      return false
    }
    let old = profile(at: now)
    var goal: ClassroomStudyGoal?
    if !cleaned.isEmpty {
      guard let midnight = calendar.dateInterval(of: .day, for: now)?.end else { return false }
      let expires = old.goal?.text == cleaned ? old.goal?.expiresAt ?? midnight : midnight
      goal = ClassroomStudyGoal(text: cleaned, done: done, expiresAt: expires)
    }
    let value = ClassroomProfile(look: look, goal: goal)
    guard old != value else { return true }
    if var seat = record.membership {
      seat.record(.profile)
      seat.pendingProfile = value
      record.membership = seat
    } else { record.profile = value }
    guard save(record) else { return false }
    if record.membership != nil {
      cancelRequest()
      message = "正在更新你的座位…"
      wake()
    } else { message = "" }
    return true
  }

  func toggleGoal() {
    let value = profile()
    guard let goal = value.goal else { return }
    saveProfile(look: value.look, text: goal.text, done: !goal.done)
  }

  private func clearWidget() {
    #if os(iOS)
    if publishesWidgets {
      #if !STUDYBUDDY_PERSONAL
      ClassroomWidgetSubscription.shared.setScope(nil)
      #endif
      ClassroomWidgetStore.clear()
    }
    #endif
  }

  func setForeground(_ active: Bool) {
    guard active != foreground else { return }
    foreground = active
    #if os(iOS) && !STUDYBUDDY_PERSONAL
    if publishesWidgets {
      widgetPush.invalidate()
      if active { _ = widgetPush.current() }
    }
    #endif
    polling?.cancel()
    polling = nil
    if !active {
      cancelRequest()
      departureGeneration = UUID()
      departing?.cancel()
      departing = nil
      // The server marks an unattended phone away while keeping its seat.
      return
    }
    if journal == nil { load() }
    wake()
    polling = Task { [weak self] in
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(ClassroomRules.shared.heartbeatSeconds)) }
        catch { return }
        guard let self else { return }
        self.wake()
      }
    }
  }

  private func load() {
    do {
      let record = try ClassroomPhoneJournal.read(url)
      journal = record
      nickname = record.lastName
      if record.membership == nil {
        entry = record.invitationCode ?? entry
        clearWidget()
      }
      message = record.membership == nil ? "" : "正在確認你的座位…"
      if let code = invitationWhileLocked { receiveInvitation(code) }
    } catch {
      message = "無法讀取這台手機的教室紀錄。請解鎖後再試一次。"
    }
  }

  func retry() {
    if journal == nil { load() }
    else if let code = invitationWhileLocked { receiveInvitation(code) }
    wake()
  }

  func receiveInvitation(_ code: String?) {
    guard let code, let invited = ClassroomCode.normalized(code) else { return }
    guard ClassroomRules.shared.hasDirectory else {
      message = "此版本未設定教室服務，請改貼房主提供的臨時直連邀請網址。"
      return
    }
    invitationWhileLocked = invited
    guard var record = journal else { return }
    if currentCode != invited {
      record.invitationCode = invited
      guard save(record) else { return }
      if record.membership == nil { entry = invited }
    }
    invitationWhileLocked = nil
  }

  func keepCurrentRoom(_ invitation: SwitchInvitation) {
    guard switchInvitation == invitation, var record = journal else { return }
    record.invitationCode = nil
    _ = save(record)
  }

  func openInvitedRoom(_ invitation: SwitchInvitation) {
    guard switchInvitation == invitation else { return }
    // The durable leave and invitation share a single journal write.
    leave()
  }

  func join() {
    guard var record = journal, record.membership == nil else { return }
    let name = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, name.count <= ClassroomRules.shared.maxNameLength,
          !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
      message = "請輸入 1 到 " + String(ClassroomRules.shared.maxNameLength) + " 字的暱稱。"
      return
    }
    guard let address = ClassroomAddress(input: entry) else {
      message = "請輸入 Mac 顯示的房間碼，或貼上朋友分享的邀請連結。"
      return
    }
    guard address.isReachableByConfiguration else {
      message = "請改貼房主提供的臨時直連邀請網址。"
      return
    }
    if record.departures.contains(where: { $0.address.code == address.code }) {
      message = "正在確認上次離開。Mac 收回原座位後，就能重新加入。"
      syncDeparture()
      return
    }
    record.lastName = name
    if record.invitationCode != address.code { record.invitationCode = nil }
    record.membership = ClassroomMembership(address: address, name: name)
    guard save(record) else { return }
    seats = []
    message = "正在加入教室…"
    wake()
  }

  struct Pairing {
    let code: String
    let deadline: ContinuousClock.Instant
  }

  func requestPairing() async throws -> Pairing {
    guard foreground, let record = journal, let member = record.membership, member.pending == nil else {
      throw PairingFailure("請先回到教室並確認座位。")
    }
    let query = ClassroomRequest(code: member.address.code, memberID: record.deviceID, credential: member.credential,
                                 name: nil, action: .pairing, sequence: member.sequence)
    let raw = try await exchange(query, member.address)
    let receivedAt = Date()
    let result = raw.withLocalDeadlines(receivedAt: receivedAt)
    try Task.checkCancellation()
    guard foreground, journal?.membership?.credential == member.credential else { throw CancellationError() }
    if let error = result.error { throw PairingFailure(Self.message(for: error)) }
    guard let code = result.pairingCode, code.utf8.count == ClassroomRules.shared.pairingLength,
          code.utf8.allSatisfy({ (48...57).contains($0) }), let deadline = result.pairingExpiresAt,
          deadline > receivedAt else { throw PairingFailure("配對碼已過期，請重新取得。") }
    let remaining = min(deadline.timeIntervalSince(receivedAt), TimeInterval(ClassroomRules.shared.pairingSeconds))
    return Pairing(code: code, deadline: .now.advanced(by: .seconds(remaining)))
  }

  private struct PairingFailure: LocalizedError {
    let reason: String
    init(_ reason: String) { self.reason = reason }
    var errorDescription: String? { reason }
  }

  func changePresence() {
    guard var record = journal, var member = record.membership, member.pending == nil else { return }
    member.record(member.isAway ? .back : .away)
    record.membership = member
    guard save(record) else { return }
    cancelRequest()
    message = member.isAway ? "正在回到座位…" : "正在保留你的座位…"
    wake()
  }

  func leave() {
    guard var record = journal, var member = record.membership else { return }
    member.record(.leave)
    member.pendingProfile = nil
    member.confirmedProfile = nil
    record.membership = nil
    if record.invitationCode == member.address.code { record.invitationCode = nil }
    record.departures.append(member)
    guard save(record) else { return }
    cancelRequest()
    seats = []
    message = ""
    entry = record.invitationCode ?? ""
    clearWidget()
    wake()
  }

  private func save(_ record: ClassroomPhoneJournal) -> Bool {
    do {
      try record.save(url)
      journal = record
      return true
    } catch {
      message = "無法儲存座位狀態。請確認手機儲存空間後再試一次。"
      return false
    }
  }

  private func cancelRequest() {
    requestGeneration = UUID()
    request?.cancel()
    request = nil
    working = false
  }

  private func wake() {
    guard foreground else { return }
    syncPresence()
    syncDeparture()
  }

  private func syncPresence() {
    guard request == nil, let record = journal, let member = record.membership else { return }
    if member.pending == nil || member.pending == .join { needsEnrollmentPoll = false }
    let generation = UUID()
    requestGeneration = generation
    working = true
    request = Task { [weak self] in
      guard let self else { return }
      var refreshAfterRejection = false
      defer {
        if self.requestGeneration == generation {
          self.request = nil
          self.working = false
          if refreshAfterRejection || (self.needsEnrollmentPoll && self.journal?.membership?.pending == nil) {
            self.syncPresence()
          }
        }
      }
      guard !Task.isCancelled else { return }
      do {
        let submitted = (member.pendingProfile ?? record.profile ?? ClassroomProfile()).visible(at: Date())
        let reply = try await self.exchange(member.request(record.deviceID, profile: submitted), member.address)
        guard !Task.isCancelled, self.requestGeneration == generation,
              var current = self.journal, var existing = current.membership,
              existing.credential == member.credential, existing.sequence == member.sequence else { return }
        if let error = reply.error {
          if existing.pending == .profile, ["stale", "invalidProfile", "invalidRequest"].contains(error) {
            let mine = reply.seats.first { $0.id == current.deviceID }
            let confirmed = mine.map { $0.profile ?? ClassroomProfile() } ?? existing.confirmedProfile
              ?? self.seats.first(where: { $0.id == current.deviceID })?.profile ?? ClassroomProfile()
            // An older journal kept its unacknowledged edit in the cross-room preferences.
            if mine?.profile != nil || existing.pendingProfile == nil { current.profile = confirmed }
            existing.pending = nil
            existing.pendingProfile = nil
            existing.confirmedProfile = confirmed
            if let mine {
              existing.isAway = mine.isAway
            }
            if let latest = reply.membershipSequence, latest > existing.sequence, latest < Int.max - 1 { existing.sequence = latest }
            current.membership = existing
            guard self.save(current) else { return }
            if mine != nil { self.publishRoster(reply, for: existing, memberID: current.deviceID) }
            // Older hosts return an empty roster on rejection. Poll once using the same seat.
            refreshAfterRejection = mine == nil
            self.message = Self.profileRejection
            return
          }
          switch error {
          case "stale":
            if let latest = reply.membershipSequence, latest >= existing.sequence, latest < Int.max - 1,
               let pending = existing.pending {
              existing.sequence = latest
              existing.record(pending)
              current.membership = existing
              guard self.save(current) else { return }
            }
            self.message = "正在重新確認最新的座位設定。"
          case "invalidProfile" where existing.pending == .join, "full", "invalidRequest", "invalidRoom", "notMember", "unauthorized":
            if existing.pending == .profile, existing.pendingProfile == nil {
              current.profile = existing.confirmedProfile ?? ClassroomProfile()
            }
            current.membership = nil
            guard self.save(current) else { return }
            self.seats = []
            self.clearWidget()
            if let invited = current.invitationCode { self.entry = invited }
            else if existing.pending == .join, self.entry.isEmpty {
              self.entry = existing.address.remoteURL.map { $0.absoluteString + "/#" + existing.address.code } ?? existing.address.code
            }
            self.message = Self.message(for: error)
          default:
            self.message = "教室狀態已改變，請再試一次。"
          }
          return
        }
        guard let mine = reply.seats.first(where: { $0.id == current.deviceID }) else {
          self.message = "正在等候 Mac 確認你的座位。"
          return
        }
        let confirmed = mine.profile ?? ClassroomProfile()
        let latest = reply.membershipSequence.flatMap { $0 > existing.sequence && $0 < Int.max - 1 ? $0 : nil }
        if existing.isAway != mine.isAway || existing.pending != nil || existing.confirmedProfile != confirmed
             || (mine.profile != nil && current.profile != confirmed) || latest != nil {
          existing.isAway = mine.isAway
          existing.pending = nil
          existing.confirmedProfile = confirmed
          existing.pendingProfile = nil
          // A host predating profiles omits the field entirely. Its default seat appearance
          // applies only here; our next room can still use the saved outfit and goal.
          if let profile = mine.profile { current.profile = profile }
          if let latest { existing.sequence = latest }
          if current.invitationCode == existing.address.code { current.invitationCode = nil }
          current.membership = existing
          guard self.save(current) else { return }
        }
        self.publishRoster(reply, for: existing, memberID: current.deviceID)
        if self.message != Self.profileRejection { self.message = "" }
      } catch {
        if !Task.isCancelled, self.requestGeneration == generation {
          self.message = (error as? LocalizedError)?.errorDescription ?? "暫時連不到教室，手機會再試。"
        }
      }
    }
  }

  private func publishRoster(_ reply: ClassroomResponse, for member: ClassroomMembership, memberID: UUID) {
    seats = reply.withLocalDeadlines().seats
    #if os(iOS)
    if publishesWidgets {
      #if !STUDYBUDDY_PERSONAL
      if #available(iOS 26.0, *) {
        ClassroomWidgetSubscription.shared.setScope(.init(address: member.address, memberID: memberID, credential: member.credential))
      }
      #endif
      ClassroomWidgetStore.update(address: member.address, memberID: memberID, seats: seats)
    }
    #endif
  }

  private func syncDeparture() {
    guard foreground, departing == nil, let record = journal, !record.departures.isEmpty else { return }
    let start = record.departures.firstIndex(where: { $0.credential == lastDeparture })
      .map { ($0 + 1) % record.departures.count } ?? 0
    let member = record.departures[start]
    lastDeparture = member.credential
    let generation = UUID()
    departureGeneration = generation
    departing = Task { [weak self] in
      guard let self else { return }
      defer { if self.departureGeneration == generation { self.departing = nil } }
      guard !Task.isCancelled else { return }
      do {
        let reply = try await self.exchange(member.request(record.deviceID, profile: self.profile()), member.address)
        guard !Task.isCancelled, self.departureGeneration == generation, var current = self.journal,
              reply.error == nil || ["notMember", "invalidRoom", "unauthorized"].contains(reply.error ?? "") else { return }
        current.departures.removeAll { $0.credential == member.credential }
        if self.save(current), current.membership == nil, current.departures.isEmpty,
           self.entry.isEmpty, self.message.isEmpty { self.message = "已離開教室。" }
      } catch {
        // Keep the exact leave sequence on disk and deliver it after the network returns.
      }
    }
  }

  private static func message(for error: String) -> String {
    switch error {
    case "full": return "這間教室已滿，請向朋友確認是否仍有空位。"
    case "invalidRoom": return "教室已關閉或房間碼不符，請向主持人確認。"
    case "invalidProfile": return "教室無法接受這份穿搭或目標。請修改後再加入。"
    case "unauthorized", "notMember": return "這個座位已失效，請重新加入教室。"
    default: return "教室無法接受這個要求，請檢查暱稱與房間碼。"
    }
  }

  private static let profileRejection = "教室未採用這次修改。請確認座位上的最新設定，再編輯穿搭或目標。"
}
