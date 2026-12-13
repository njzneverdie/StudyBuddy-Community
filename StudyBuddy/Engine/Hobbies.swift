import Foundation

struct HobbySettings: Codable {
  struct Item: Codable { var name, symbol: String }
  struct Option: Codable {
    let action: HobbyAction
    let title: String
    let seconds: TimeInterval
    let items: [Item]
  }
  let minInterval, maxInterval, invitationSeconds: TimeInterval
  let recentLimit: Int
  let studyActions: [HobbyAction]
  let queuedMessage, acceptedMessage, declinedMessage: String
  let activities: [Option]

  var valid: Bool {
    minInterval > 0 && maxInterval >= minInterval && invitationSeconds > 0 && recentLimit > 0
      && !studyActions.isEmpty && Set(studyActions).count == studyActions.count
      && Set(studyActions).isSubset(of: Set(activities.map(\.action)))
      && !studyActions.contains(.cooking) && !studyActions.contains(.baking)
      && [queuedMessage, acceptedMessage, declinedMessage].allSatisfy { !$0.isEmpty }
      && !activities.isEmpty && Set(activities.map(\.action)).count == activities.count
      && activities.allSatisfy { option in
        option.seconds > 0 && !option.title.isEmpty && !option.items.isEmpty
          && option.items.allSatisfy { !$0.name.isEmpty && !$0.symbol.isEmpty }
      }
  }
}

struct HobbySession {
  struct BakeStart {
    let frame: CompanionSnapshot.Scene.Frame
    let stage: Int
    let thinness: Double
    let sick: Bool
  }
  let action: HobbyAction
  var isPreview: Bool
  let actionTitle, item, title: String
  let startedAt: Date
  let duration: TimeInterval
  var bakeStart: BakeStart?
  func progress(at date: Date) -> Double {
    min(1, max(0, date.timeIntervalSince(startedAt) / duration))
  }
}

struct TasteInvitation: Codable, Identifiable, Equatable {
  let id: UUID
  let title, symbol: String
  let expiresAt: Date
}

extension Buddy {
  func canDoHobby(at now: Date, visible: Bool, preview: Bool = false) -> Bool {
    if !preview && bedtimeScene(at: now).isSleeping { return false }
    let available = activity == .neutral || activity == .study || (preview && activity == .idle)
    guard visible, !displayPaused, !offline, available, !state.sick, taskCompanion.session == nil,
          exerciseIndex == nil, wash == nil, loungeUntil == nil, tryOn.map({ now < $0.until }) != true,
          !approachingMeal, c.dailyLife.meal(at: now) == nil, wateringSince == nil,
          now.timeIntervalSince(ateAt) >= (mealDish == nil ? c.eventDuration : c.dailyLife.eatingSeconds),
          now.timeIntervalSince(levelAt) >= c.eventDuration else { return false }
    return true
  }

  func cancelHobby() {
    nextHobbyAt = nil
    lastHobbyTick = nil
    if hobby != nil { hobby = nil }
  }

  private func hobbyBubble(_ message: String, at now: Date) {
    bubble = message
    bubbleEnd = now.addingTimeInterval(c.bubbleDuration)
    nextBubble = bubbleEnd.addingTimeInterval(c.bubbleMin)
  }

  func requestHobby(_ action: HobbyAction, now: Date = Date(), visible: Bool, tick: TimeInterval? = nil) {
    guard c.hobbies.activities.contains(where: { $0.action == action }) else { return }
    if hobby?.action == action {
      if hobby?.isPreview == false { hobby?.isPreview = true }
      queuedHobby = nil
      return
    }
    if queuedHobby == action { return }
    if startHobby(action, now: now, visible: visible, tick: tick, preview: true) {
      queuedHobby = nil
    } else {
      queuedHobby = action
      hobbyBubble(c.hobbies.queuedMessage, at: now)
    }
  }

  @discardableResult func startHobby(_ requested: HobbyAction? = nil, now: Date = Date(),
                                      visible: Bool = true, tick: TimeInterval? = nil, preview: Bool = false) -> Bool {
    guard canDoHobby(at: now, visible: visible, preview: preview) else { return false }
    // An outstanding dish can be tasted before another cooking session starts.
    if let invitation = tasteInvitation, now < invitation.expiresAt,
       requested == nil || requested == .cooking || requested == .baking { return false }
    let settings = c.hobbies
    let studying = activity == .study && !preview
    let available = studying ? settings.studyActions : settings.activities.map(\.action)
    if let requested, !available.contains(requested) { return false }
    let recent = state.recentHobbies ?? []
    var bag = ((studying ? state.studyHobbyBag : state.hobbyBag) ?? []).filter { available.contains($0) }
    if bag.isEmpty { bag = available.shuffled() }
    let action = requested ?? bag.first(where: { !recent.suffix(settings.recentLimit).contains($0) })
      ?? bag.first(where: { $0 != recent.last }) ?? bag[0]
    guard let option = settings.activities.first(where: { $0.action == action }),
          let item = option.items.randomElement() else { return false }
    bag.removeAll { $0 == action }
    if studying { state.studyHobbyBag = bag } else { state.hobbyBag = bag }
    state.recentHobbies = Array((recent + [action]).suffix(settings.recentLimit))
    hobby = HobbySession(action: action, isPreview: preview, actionTitle: option.title, item: item.symbol, title: item.name,
                         startedAt: now, duration: option.seconds)
    nextHobbyAt = nil
    hobbyStartTick = tick ?? uptime
    lastHobbyTick = hobbyStartTick
    if action == .baking, let observed = phoneScene(at: now).frame(at: now), observed.hobby == .baking {
      hobby?.bakeStart = .init(frame: observed, stage: state.stage(c), thinness: state.thinness, sick: state.sick)
    }
    persist()
    return true
  }

  func updateHobby(now: Date, tick: TimeInterval, visible: Bool) {
    if let invitation = tasteInvitation, now >= invitation.expiresAt {
      tasteInvitation = nil
      state.pendingTaste = nil
      persist()
    }
    if let queued = queuedHobby, !c.hobbies.activities.contains(where: { $0.action == queued }) { queuedHobby = nil }
    let preview = hobby?.isPreview == true || queuedHobby != nil
    guard canDoHobby(at: now, visible: visible, preview: preview) else {
      // Brief watering or meal interruptions must not continually restart a longer idle delay.
      if let session = hobby {
        if session.isPreview && queuedHobby == nil && visible && !offline && !displayPaused
          && !state.sick && activity != .distraction {
          queuedHobby = session.action
          hobbyBubble(c.hobbies.queuedMessage, at: now)
        }
        cancelHobby()
      }
      return
    }
    if let queued = queuedHobby, startHobby(queued, now: now, visible: visible, tick: tick, preview: true) {
      queuedHobby = nil
      return
    }
    if let session = hobby {
      if !session.isPreview && activity == .study && !c.hobbies.studyActions.contains(session.action) { cancelHobby(); return }
      // A sleeping or suspended process cannot earn a finished item by skipping forward.
      guard let last = lastHobbyTick, tick >= last, tick - last <= c.companion.clockSeconds * 4 else {
        cancelHobby()
        return
      }
      lastHobbyTick = tick
      guard tick - hobbyStartTick >= session.duration else { return }
      if let start = session.bakeStart,
         let memory = CompanionSnapshot.BakeMemory.completed(title: session.title, observed: start.frame,
             at: now, stage: start.stage, thinness: start.thinness, sick: start.sick) {
        state.lastBake = memory
      }
      record(session.item, session.actionTitle + "完成了「" + session.title + "」。", at: now)
      if session.action == .cooking || session.action == .baking {
        let invitation = TasteInvitation(id: UUID(), title: session.title, symbol: session.item,
                                        expiresAt: now.addingTimeInterval(c.hobbies.invitationSeconds))
        tasteInvitation = invitation
        state.pendingTaste = invitation
      }
      cancelHobby()
      persist()
      return
    }
    guard tasteInvitation == nil else { return }
    if let next = nextHobbyAt {
      if now >= next { _ = startHobby(now: now, visible: visible, tick: tick) }
    } else {
      nextHobbyAt = now.addingTimeInterval(Double.random(in: c.hobbies.minInterval...c.hobbies.maxInterval))
    }
  }

  @discardableResult func respondToTaste(_ id: UUID, accept: Bool, now: Date = Date()) -> Bool {
    guard let invitation = tasteInvitation, invitation.id == id else { return false }
    let valid = now < invitation.expiresAt
    tasteInvitation = nil
    state.pendingTaste = nil
    if valid && accept { record(invitation.symbol, "一起嚐了" + invitation.title + "。", at: now) }
    if valid { hobbyBubble(accept ? c.hobbies.acceptedMessage : c.hobbies.declinedMessage, at: now) }
    persist()
    return valid
  }
}
