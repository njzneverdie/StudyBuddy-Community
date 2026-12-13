import Foundation

extension Buddy {
  /// Captures the current scene, plus only the remaining steps of a wash that has already begun.
  func phoneScene(at now: Date, previous: CompanionSnapshot.Scene? = nil) -> CompanionSnapshot.Scene {
    typealias Scene = CompanionSnapshot.Scene
    let ceiling = now.addingTimeInterval(Scene.maximumLifetime)
    let lease = min(Scene.maximumLifetime / 2, max(c.settlementSeconds, c.eventDuration))
    let leaseEnd = now.addingTimeInterval(2 * lease)
    let sprite = displayedAction(at: now)
    let phase = min(max(0, state.gardenVisits ?? 0), c.companion.plants.count - 1)
    let holiday = c.companion.holiday(on: now)
    let meal = visibleMeal(now)
    var frame = Scene.Frame(startsAt: now, endsAt: leaseEnd, action: .idle, sprite: sprite)
    frame.plant = phase == c.companion.plants.count - 1 ? c.journal.crop.symbol : c.companion.plants[phase]
    frame.holiday = holiday?.symbol
    frame.snow = holiday?.effect == "snow" && sprite != "lounge"
    frame.visitorStudying = visitorStudying
    frame.heartUntil = heartUntil > now ? heartUntil : nil
    if let invite = tasteInvitation, now < invite.expiresAt {
      frame.tasteSymbol = invite.symbol; frame.tasteTitle = invite.title; frame.tasteUntil = invite.expiresAt
    }
    frame.meal = meal?.name
    frame.studyMinutes = Int(state.studyMinutes)
    switch activity {
    case .study: frame.activity = "study"
    case .idle: frame.activity = "idle"
    case .distraction: frame.activity = "distraction"
    case .neutral: frame.activity = "neutral"
    }
    frame.dishes = Array((meal?.dishes.map(\.symbol) ?? []).prefix(32))
    var scheduledEnd: Date?
    if sprite == "workout", let index = exerciseIndex {
      frame.action = .workout
      frame.exercise = c.dailyLife.exercises[index].move.rawValue
      if let kit = gymKit(for: activeSet ? (state.completedSets ?? 0) : index) {
        frame.outfit = kit.cut.rawValue; frame.fabric = kit.fabric; frame.trim = kit.trim
      }
      let reps = activeSet ? c.companion.reps : c.dailyLife.previewReps
      frame.setStartedAt = now.addingTimeInterval(-exerciseElapsed)
      frame.repSeconds = c.companion.repSeconds
      frame.totalReps = reps
      scheduledEnd = now.addingTimeInterval(Double(reps) * c.companion.repSeconds - exerciseElapsed)
    } else if let wash {
      var frames: [Scene.Frame] = []
      var start = now
      for index in wash.index..<min(wash.actions.count, wash.index + Scene.maximumFrames) {
        let action = wash.actions[index]
        let remaining = c.dailyLife.hygiene.step(action).seconds - (index == wash.index ? wash.elapsed : 0)
        let end = min(ceiling, start.addingTimeInterval(max(0, remaining)))
        if start < end {
          var step = frame
          step.startsAt = start; step.endsAt = end
          switch action {
          case .shower: step.action = .shower
          case .brush: step.action = .brush
          case .washFace: step.action = .washFace
          }
          step.sprite = "idle"
          frames.append(step)
        }
        start = end
        if start >= ceiling { break }
      }
      if !frames.isEmpty { return Scene(frames: frames).reusing(previous, at: now, tolerance: c.companion.clockSeconds * 2) }
    } else {
      if let outfit = outfit(on: now) {
        frame.outfit = outfit.style.rawValue; frame.fabric = outfit.fabric; frame.trim = outfit.trim
        let pin = c.weeklyLife.pin(on: now)
        frame.pin = pin.symbol; frame.pinColor = pin.color
      }
      frame.action = Scene.Action(rawValue: sprite) ?? .idle
      switch sprite {
      case "oilPainting":
        if let work = taskCompanion.session?.painting {
          frame.action = .hobby
          frame.sprite = "idle"
          frame.hobby = .painting
          frame.hobbyItem = work.symbol
        }
      case "hobby":
        if let hobby {
          frame.action = .hobby
          frame.sprite = "idle"
          frame.hobby = hobby.action
          frame.hobbyItem = hobby.item
          frame.hobbyStartedAt = hobby.startedAt
          frame.hobbyDuration = hobby.duration
          scheduledEnd = hobby.startedAt.addingTimeInterval(hobby.duration)
        }
      case "eat":
        frame.food = mealDish == nil ? foodSize.flatMap { c.foodSymbols[$0] } : servedSymbol
        scheduledEnd = ateAt.addingTimeInterval(mealDish == nil ? c.eventDuration : c.dailyLife.eatingSeconds)
      case "lounge":
        frame.juice = loungeJuice?.symbol; frame.juiceColor = loungeJuice?.color
        scheduledEnd = loungeUntil
      case "levelup": scheduledEnd = levelAt.addingTimeInterval(c.eventDuration)
      default:
        if let since = wateringSince, (sprite == "idle" || sprite == "walk") {
          frame.action = .watering; scheduledEnd = since.addingTimeInterval(c.companion.wateringSeconds)
        } else if activity == .study && (sprite == "idle" || sprite == "walk") {
          frame.action = .study
        } else if let reaction = phoneReaction, reaction.face(at: now) != .calm,
                  sprite == reaction.face(at: now).sprite {
          scheduledEnd = reaction.face(at: now) == .angry ? reaction.softens : reaction.ends
        } else if sprite == "frown", activity == .distraction {
          scheduledEnd = changed.addingTimeInterval(c.angrySeconds)
        }
      }
    }
    frame.endsAt = min(ceiling, max(now.addingTimeInterval(c.companion.clockSeconds), scheduledEnd ?? leaseEnd))
    if scheduledEnd == nil { frame.renewable = true }
    return Scene(frames: [frame]).reusing(previous, at: now, tolerance: c.companion.clockSeconds * 2,
                                           renewBefore: frame.renewable == true ? lease / 4 : nil)
  }
}

private extension CompanionSnapshot.Scene {
  /// Use the timestamps already delivered when a new sample describes the same live scene.
  func reusing(_ previous: Self?, at date: Date, tolerance: TimeInterval, renewBefore: TimeInterval? = nil) -> Self {
    guard let previous, previous.frame(at: date) != nil else { return self }
    let pending = previous.frames.filter { date < $0.endsAt }
    guard pending.count == frames.count, pending.count == previous.frames.count else { return self }
    for (old, new) in zip(pending, frames) {
      if let renewBefore {
        if old.endsAt.timeIntervalSince(date) <= renewBefore { return self }
      } else if abs(old.endsAt.timeIntervalSince(new.endsAt)) > tolerance { return self }
      var normalized = new
      normalized.startsAt = old.startsAt
      normalized.endsAt = old.endsAt
      if let oldStart = old.setStartedAt, let newStart = new.setStartedAt, abs(oldStart.timeIntervalSince(newStart)) <= tolerance {
        normalized.setStartedAt = oldStart
      }
      if normalized != old { return self }
    }
    return previous
  }
}
