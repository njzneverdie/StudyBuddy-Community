import CryptoKit
import Foundation

/// The host owns the seat order. A disconnected phone keeps its place until it leaves the room.
struct ClassroomRoster {
  fileprivate struct Membership: Codable, Hashable {
    let id: UUID
    let credential: Data
  }

  fileprivate struct SavedEntry: Codable, Equatable {
    let seat: ClassroomSeat
    let credential: Data
    let lastAction: ClassroomAction
    let sequence: Int
    let voice: ClassroomVoice.Snapshot
  }

  struct Snapshot: Codable, Equatable {
    fileprivate let code: String
    fileprivate let entries: [SavedEntry]
    fileprivate let departures: [Membership: Int]
  }

  private enum RecoveryError: Error { case invalidSnapshot }

  private struct Entry {
    var seat: ClassroomSeat
    let member: Membership
    var lastContact: TimeInterval
    var lastAction: ClassroomAction
    var sequence: Int
    var voice = ClassroomVoice()
  }

  private let code: String
  private let rules: ClassroomRules
  private let wallClock: () -> Date
  private var entries: [Entry] = []
  // A delayed join must not recreate a seat after the phone has knowingly given it up.
  private var departures: [Membership: Int] = [:]

  init(code: String, rules: ClassroomRules = .shared, wallClock: @escaping () -> Date = Date.init) {
    self.wallClock = wallClock
    self.code = code
    self.rules = rules
  }

  init(code: String, restoring snapshot: Snapshot, rules: ClassroomRules = .shared,
       wallClock: @escaping () -> Date = Date.init) throws {
    self.init(code: code, rules: rules, wallClock: wallClock)
    guard snapshot.code == code, snapshot.entries.count <= rules.maxSeats,
          snapshot.departures.count <= max(512, rules.maxSeats * 64),
          Set(snapshot.entries.map(\.seat.id)).count == snapshot.entries.count,
          snapshot.departures.allSatisfy({ $0.key.credential.count == SHA256.byteCount && $0.value >= 0 })
    else { throw RecoveryError.invalidSnapshot }
    for entry in snapshot.entries {
      let member = Membership(id: entry.seat.id, credential: entry.credential)
      guard entry.credential.count == SHA256.byteCount, entry.sequence >= 0, entry.voice.isValid,
            entry.sequence > (snapshot.departures[member] ?? -1), entry.seat.bubble == nil,
            [.join, .away, .back, .profile].contains(entry.lastAction) else { throw RecoveryError.invalidSnapshot }
      // Monotonic leases from an earlier process cannot establish current presence.
      entries.append(Entry(seat: entry.seat, member: member, lastContact: -.infinity,
                           lastAction: entry.lastAction, sequence: entry.sequence, voice: ClassroomVoice(restoring: entry.voice)))
    }
    departures = snapshot.departures
  }

  var snapshot: Snapshot {
    let saved = entries.map {
      SavedEntry(seat: $0.seat, credential: $0.member.credential, lastAction: $0.lastAction,
                 sequence: $0.sequence, voice: $0.voice.snapshot)
    }
    return Snapshot(code: code, entries: saved, departures: departures)
  }

  static func mayChangeSnapshot(_ action: ClassroomAction) -> Bool {
    switch action {
    case .watch, .poll, .studyPulse, .pairing: return false
    case .join, .leave, .away, .back, .profile, .claimSpeaker, .say: return true
    }
  }

  func seats(at now: TimeInterval) -> [ClassroomSeat] {
    let date = wallClock()
    return entries.map { entry in
      var seat = entry.seat
      seat.profile = seat.profile?.visible(at: date)
      seat.isAway = seat.isAway || now - entry.lastContact >= Double(rules.awayAfterSeconds)
      if !seat.isAway, let until = entry.voice.bubbleUntil, now < until {
        seat.bubble = entry.voice.bubble
      }
      return seat
    }
  }

  func nextChange(after now: TimeInterval) -> TimeInterval? {
    var next: TimeInterval?
    let date = wallClock()
    for entry in entries {
      if let expires = entry.seat.profile?.goal?.expiresAt, expires > date {
        let deadline = now + expires.timeIntervalSince(date)
        next = min(next ?? deadline, deadline)
      }
      guard !entry.seat.isAway else { continue }
      let away = entry.lastContact + Double(rules.awayAfterSeconds)
      guard away > now else { continue }
      let bubble = entry.voice.bubbleUntil.flatMap { $0 > now ? $0 : nil }
      let edge = min(away, bubble ?? away)
      next = min(next ?? edge, edge)
    }
    return next
  }

  private func checkedProfile(_ profile: ClassroomProfile) -> ClassroomProfile? {
    guard rules.furOptions.contains(profile.look.fur), rules.outfitOptions.contains(profile.look.outfit) else { return nil }
    let now = wallClock()
    var result = profile.visible(at: now)
    if var goal = result.goal {
      let text = goal.text.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !text.isEmpty, text.count <= rules.maxGoalLength, text.utf8.count <= rules.maxGoalLength * 16,
            !text.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }),
            goal.expiresAt.timeIntervalSince(now) <= Double(rules.maximumGoalLifetimeSeconds) else { return nil }
      goal.text = text
      result.goal = goal
    }
    return result
  }

  mutating func apply(_ request: ClassroomRequest, at now: TimeInterval) -> (Int, ClassroomResponse) {
    func failure(_ status: Int, _ message: String) -> (Int, ClassroomResponse) {
      (status, ClassroomResponse(seats: [], error: message))
    }
    guard ClassroomCode.normalized(request.code) == code else { return failure(404, "invalidRoom") }
    if request.action == .watch {
      return (200, ClassroomResponse(seats: seats(at: now), error: nil))
    }
    guard request.sequence >= 0, (32...128).contains(request.credential.utf8.count),
          request.credential.utf8.allSatisfy({ (33...126).contains($0) }) else {
      return failure(400, "invalidRequest")
    }
    let member = Membership(id: request.memberID, credential: ClassroomVoice.digest(request.credential))
    if let index = entries.firstIndex(where: { $0.member.id == member.id }) {
      let away = entries[index].seat.isAway || now - entries[index].lastContact >= Double(rules.awayAfterSeconds)
      if away || (entries[index].voice.bubbleUntil.map { $0 <= now } ?? false) {
        entries[index].voice.hideBubble()
      }
      let owner = entries[index].member.credential
      do {
        switch request.action {
        case .studyPulse:
          guard entries[index].voice.isPairedMac(member.credential) else { throw ClassroomVoice.Issue.unauthorized }
          // Explicit away takes precedence over activity on a paired computer.
          if !entries[index].seat.isAway { entries[index].lastContact = now }
          return (200, ClassroomResponse(seats: seats(at: now), error: nil))
        case .pairing:
          guard member.credential == owner else { throw ClassroomVoice.Issue.unauthorized }
          let used = Set(entries.compactMap { $0.voice.pin }.filter { $0.validUntil > now }.map(\.value))
          let pin = entries[index].voice.offerPIN(now: now, rules: rules, excluding: used)
          return (200, ClassroomResponse(seats: seats(at: now), error: nil, pairingCode: pin.value, pairingExpiresAt: pin.expiresAt))
        case .claimSpeaker:
          try entries[index].voice.claim(request, owner: owner, credential: member.credential, now: now, rules: rules)
          return (200, ClassroomResponse(seats: seats(at: now), error: nil))
        case .say:
          try entries[index].voice.say(request, owner: owner, credential: member.credential, away: away, now: now, rules: rules)
          return (200, ClassroomResponse(seats: seats(at: now), error: nil))
        default: break
        }
      } catch let issue as ClassroomVoice.Issue {
        return failure(issue.status, issue.rawValue)
      } catch {
        return failure(400, "invalidRequest")
      }
      guard entries[index].member == member else { return failure(403, "unauthorized") }
      if request.action == .poll {
        entries[index].lastContact = now
        return (200, ClassroomResponse(seats: seats(at: now), error: nil,
                                       membershipSequence: entries[index].sequence))
      } else if request.sequence == entries[index].sequence && request.action == entries[index].lastAction {
        // Two tabs can reuse a sequence for distinct edits. Acknowledge only the same edit.
        if request.action == .profile {
          guard let incoming = request.profile, let profile = checkedProfile(incoming),
                profile == entries[index].seat.profile?.visible(at: wallClock()) else {
            return (409, ClassroomResponse(seats: seats(at: now), error: "stale",
                                          membershipSequence: entries[index].sequence))
          }
        }
        entries[index].lastContact = now
      } else {
        guard request.sequence > entries[index].sequence else {
          return (409, ClassroomResponse(seats: seats(at: now), error: "stale",
                                         membershipSequence: entries[index].sequence))
        }
        if request.action == .leave {
          departures[member] = request.sequence
          entries.remove(at: index)
        } else {
          if request.action == .profile {
            guard let incoming = request.profile, let profile = checkedProfile(incoming) else {
              return failure(400, "invalidProfile")
            }
            entries[index].seat.profile = profile
          }
          entries[index].lastContact = now
          entries[index].lastAction = request.action
          entries[index].sequence = request.sequence
          if request.action == .away {
            entries[index].seat.isAway = true
            entries[index].voice.hideBubble()
          }
          if request.action == .back { entries[index].seat.isAway = false }
        }
      }
    } else {
      let canRemember = departures[member] != nil || departures.count + entries.count < max(512, rules.maxSeats * 64)
      // A cancellation can overtake its original join request in the network.
      if request.action == .leave {
        guard canRemember else { return failure(409, "full") }
        if let previous = departures[member], request.sequence < previous { return failure(409, "stale") }
        departures[member] = request.sequence
        return (200, ClassroomResponse(seats: seats(at: now), error: nil))
      }
      if let sequence = departures[member] {
        guard request.action == .join else { return failure(404, "notMember") }
        guard request.sequence > sequence else { return failure(409, "stale") }
      } else if request.action != .join {
        return failure(404, "notMember")
      }
      let name = (request.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      guard !name.isEmpty, name.count <= rules.maxNameLength, name.utf8.count <= rules.maxNameLength * 8,
            !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
        return failure(400, "invalidRequest")
      }
      guard entries.count < rules.maxSeats else { return failure(409, "full") }
      // Bound memory for a room that is kept open indefinitely. Known members may still return.
      guard canRemember else {
        return failure(409, "full")
      }
      let profile = request.profile.flatMap(checkedProfile)
      if request.profile != nil && profile == nil { return failure(400, "invalidProfile") }
      entries.append(Entry(seat: ClassroomSeat(id: member.id, name: name, isAway: false, profile: profile),
                           member: member, lastContact: now, lastAction: .join, sequence: request.sequence))
    }
    return (200, ClassroomResponse(seats: seats(at: now), error: nil))
  }
}
