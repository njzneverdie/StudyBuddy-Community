import Foundation

struct CursorPlaySettings: Codable {
  let dwellSeconds, roundSeconds, rollSeconds, cooldownSeconds: Double
  let bandHeight, startReach, stride, speed: Double
  let pounces: Int
  var valid: Bool {
    [dwellSeconds, roundSeconds, rollSeconds, cooldownSeconds, bandHeight, startReach, stride, speed]
      .allSatisfy { $0.isFinite && $0 > 0 } && pounces > 0
  }
}

struct CursorPlay {
  enum Phase { case waiting, watching, chasing, rolling }
  private(set) var phase = Phase.waiting
  private(set) var light = CGPoint.zero
  private(set) var direction = 0.0
  private var began = 0.0, turnX = 0.0, coolUntil = 0.0
  private var passes = 0

  mutating func stop(at now: Double, settings: CursorPlaySettings) {
    if phase == .chasing || phase == .rolling { coolUntil = now + settings.cooldownSeconds }
    phase = .waiting
    direction = 0
    passes = 0
  }

  mutating func step(point: CGPoint, dogX: Double, size: Double, width: Double, height: Double,
                     now: Double, enabled: Bool, settings s: CursorPlaySettings) -> Bool {
    let inBand = point.y > size && point.y <= min(height, size * (1 + s.bandHeight))
      && point.x >= 0 && point.x <= width
    guard enabled, now >= coolUntil else { stop(at: now, settings: s); return false }
    if phase == .rolling {
      if now - began >= s.rollSeconds { stop(at: now, settings: s) }
      return phase == .rolling
    }
    guard inBand else { stop(at: now, settings: s); return false }
    light = point
    switch phase {
    case .waiting:
      guard abs(point.x - dogX) <= size * s.startReach else { return false }
      phase = .watching; began = now
    case .watching:
      guard abs(point.x - dogX) <= size * s.startReach else { stop(at: now, settings: s); return false }
      if now - began >= s.dwellSeconds {
        phase = .chasing; turnX = point.x; began = now
      }
    case .chasing:
      if now - began >= s.roundSeconds { stop(at: now, settings: s); return false }
      // Measure alternating sweeps from their actual turning points.
      if direction > 0 { turnX = max(turnX, point.x) }
      if direction < 0 { turnX = min(turnX, point.x) }
      let delta = point.x - turnX
      if abs(delta) >= size * s.stride {
        passes += 1; direction = delta > 0 ? 1 : -1; turnX = point.x
        if passes >= s.pounces { phase = .rolling; began = now }
      }
    case .rolling: break
    }
    return true
  }
}

extension Buddy {
  func playWithCursor(_ point: CGPoint, now: Double, dt: Double, available: Bool) -> Bool {
    let free = available && activity == .neutral && !offline && !displayPaused
      && taskCompanion.session == nil && hobby == nil && tasteInvitation == nil && wash == nil
      && exerciseIndex == nil && !state.sick && loungeUntil == nil && !approachingMeal
      && wateringSince == nil && visitorStudying == nil && visibleMeal(Date()) == nil
      && bedtimeScene(at: Date()) == .awake
      && ["idle", "walk"].contains(displayedAction(at: Date()))
    guard cursorPlay.step(point: point, dogX: x, size: c.petSize, width: c.width, height: c.height,
                          now: now, enabled: free, settings: c.cursorPlay) else { return false }
    if cursorPlay.phase == .chasing {
      let target = min(walkingLimit, max(c.petSize / 2, point.x))
      let delta = target - x
      if abs(delta) > 1 {
        let facing = delta > 0 ? 1.0 : -1.0
        if direction != facing { direction = facing }
        x += facing * min(abs(delta), dt * c.cursorPlay.speed)
      }
    }
    return true
  }
}
